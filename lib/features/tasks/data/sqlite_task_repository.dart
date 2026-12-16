import 'package:nexora/core/ids/id_generator.dart';
import 'package:nexora/core/ids/random_id_generator.dart';
import 'package:nexora/features/tasks/application/repository_exception.dart';
import 'package:nexora/features/tasks/application/task_repository.dart';
import 'package:nexora/features/tasks/domain/calendar_date.dart';
import 'package:nexora/features/tasks/domain/due_time.dart';
import 'package:nexora/features/tasks/domain/project.dart';
import 'package:nexora/features/tasks/domain/task.dart';
import 'package:nexora/features/tasks/domain/task_priority.dart';
import 'package:nexora/features/tasks/domain/task_status.dart';
import 'package:nexora/features/tasks/domain/task_validation.dart';
import 'package:nexora/features/tasks/domain/trash_entry.dart';
import 'package:sqlite3/sqlite3.dart';

import 'entity_patch.dart';
import 'local_database.dart';
import 'outbox_store.dart';

/// Durable [TaskRepository] over a [LocalDatabase].
///
/// Every write runs in one `BEGIN IMMEDIATE` transaction. The domain row and its
/// `sync_outbox` operation commit together, and a failed write rolls back both.
/// The returned future completes only after `COMMIT`, so a successful save means
/// the change is durable.
///
/// Phase 3 S5 (schema v2): new entities store version 0 (never synchronized);
/// an edit queues a changed-fields-only patch that folds into a pending
/// operation; demo data and everything created under it is `local_only`;
/// unclassified entities (migrated legacy rows) never produce operations; a
/// task with live children cannot be deleted until the S3 atomicity protocol.
final class SqliteTaskRepository
    implements TaskRepository, ProjectStore, TreeDeleter, TrashStore {
  SqliteTaskRepository(
    this._db, {
    required this.ownerId,
    DateTime Function()? now,
    IdGenerator? ids,
    bool Function()? dueTimeSyncs,
    bool Function()? trashSyncs,
  }) : _dueTimeSyncs = dueTimeSyncs ?? (() => true),
       _trashSyncs = trashSyncs ?? (() => true),
       _now = now ?? (() => DateTime.now().toUtc()),
       _ids = ids ?? RandomIdGenerator() {
    _outbox = OutboxStore(_db, ids: _ids, now: _now);
  }

  final LocalDatabase _db;
  late final OutboxStore _outbox;

  /// The owning user. Written to every local row.
  final String ownerId;
  final DateTime Function() _now;
  final IdGenerator _ids;

  /// Whether the server of this account stores a due time. A task that
  /// synchronizes refuses a new or changed time while it does not (the time would
  /// exist on this device only). Always true for a repository that never syncs.
  final bool Function() _dueTimeSyncs;

  /// Whether the server of this account supports the Trash (`features`).
  final bool Function() _trashSyncs;

  // ---------------------------------------------------------------- reads

  @override
  Future<List<Project>> loadProjects() async {
    return _run(() {
      final rows = _db.raw.select(
        'SELECT id, name, sort_order FROM projects '
        'WHERE deleted_at IS NULL AND trashed_at IS NULL ORDER BY sort_order, id',
      );
      return [
        for (final row in rows)
          Project(
            id: row['id'] as String,
            name: row['name'] as String,
            position: (row['sort_order'] as int),
          ),
      ];
    });
  }

  @override
  Future<List<Task>> loadTasks() async {
    return _run(() {
      final rows = _db.raw.select(
        'SELECT id, project_id, parent_id, title, notes, status, priority, '
        'due_date, due_time, sort_order FROM tasks WHERE deleted_at IS NULL AND trashed_at IS NULL '
        'ORDER BY project_id, parent_id, sort_order, id',
      );
      return [
        for (final row in rows)
          Task(
            id: row['id'] as String,
            projectId: row['project_id'] as String,
            parentId: row['parent_id'] as String?,
            title: row['title'] as String,
            notes: (row['notes'] as String?) ?? '',
            status: _statusFromColumn(row['status'] as String),
            priority: _priorityFromColumn(row['priority'] as String),
            dueDate: _dateFromColumn(row['due_date'] as String?),
            // A time without a date cannot exist (check constraint); be strict anyway.
            dueTime: row['due_date'] == null
                ? null
                : DueTime.tryParse(row['due_time'] as String?),
            position: row['sort_order'] as int,
          ),
      ];
    });
  }

  // --------------------------------------------------------------- writes

  @override
  Future<void> saveTask(Task task) async {
    if (task.title.length > maxTitleLength) {
      // The server accepts at most 200 UTF-16 units. Refuse here so the local
      // database never holds a title that could not be pushed later.
      throw RepositoryException('title exceeds $maxTitleLength characters');
    }
    _run(() => _transaction(() => _upsertTask(task)));
  }

  /// Inserts or updates a project, in one transaction with its outbox entry.
  @override
  Future<void> saveProject(Project project) async {
    _run(() => _transaction(() => _upsertProject(project)));
  }

  /// Writes many projects and tasks in ONE transaction: all of them or none (used
  /// by the local-data import). [tasks] must list every parent before its
  /// children. [meta] is written in the same transaction. [beforeCommit] is a test
  /// seam that runs after the writes and before COMMIT; if it throws, everything
  /// is rolled back.
  Future<void> importBatch({
    required List<Project> projects,
    required List<Task> tasks,
    Map<String, String> meta = const {},
    void Function()? beforeCommit,
  }) async {
    for (final task in tasks) {
      if (task.title.length > maxTitleLength) {
        throw RepositoryException('title exceeds $maxTitleLength characters');
      }
    }
    _run(
      () => _transaction(() {
        for (final project in projects) {
          _upsertProject(project);
        }
        for (final task in tasks) {
          _upsertTask(task);
        }
        for (final entry in meta.entries) {
          _setMeta(entry.key, entry.value);
        }
        beforeCommit?.call();
      }),
    );
  }

  /// Marks a task deleted. The row is kept and, for a synchronized task, a delete
  /// operation is queued. The server-owned version is not changed by a local edit.
  /// Deleting an unknown or already deleted task is an error. A task with live
  /// children is refused (tree deletion needs the S3 atomicity protocol, so the
  /// server never sees a half-deleted tree).
  Future<void> softDeleteTask(String id) async {
    _run(
      () => _transaction(() {
        final row = _taskRow(id);
        if (row == null || row['deleted_at'] != null) {
          throw RepositoryException('no live task $id to delete');
        }
        final children = _db.raw.select(
          'SELECT 1 FROM tasks WHERE parent_id = ? AND deleted_at IS NULL LIMIT 1',
          [id],
        );
        if (children.isNotEmpty) {
          throw RepositoryException('task $id has live subtasks');
        }
        final now = _iso();
        _db.raw.execute(
          'UPDATE tasks SET deleted_at = ?, updated_at = ? WHERE id = ?',
          [now, now, id],
        );
        if (row['sync_scope'] == 'synced') {
          _outbox.recordDelete(
            entityType: 'task',
            entityId: id,
            storedVersion: row['version'] as int,
          );
        }
      }),
    );
  }

  /// Deletes a task together with every live descendant in one transaction
  /// (S3 atomic tree delete). Each entity is tombstoned locally; for a
  /// synchronized task one delete operation lists the whole subtree, which the
  /// server applies completely or not at all. At most 1,000 descendants.
  @override
  Future<void> softDeleteTaskTree(String id) async {
    _run(() => _transaction(() => _deleteTree('task', id)));
  }

  /// Deletes a project together with all its live tasks, like [softDeleteTaskTree].
  @override
  Future<void> softDeleteProjectTree(String id) async {
    _run(() => _transaction(() => _deleteTree('project', id)));
  }

  void _deleteTree(String entityType, String id) {
    final table = entityType == 'project' ? 'projects' : 'tasks';
    final rows = _db.raw.select('SELECT * FROM $table WHERE id = ?', [id]);
    if (rows.isEmpty || rows.single['deleted_at'] != null) {
      throw RepositoryException('no live $entityType $id to delete');
    }
    final root = rows.single;
    final descendants = entityType == 'project'
        ? _db.raw.select(
            'SELECT id, sync_scope FROM tasks WHERE project_id = ? AND deleted_at IS NULL',
            [id],
          )
        : _db.raw.select(
            'WITH RECURSIVE d(id) AS ('
            'SELECT id FROM tasks WHERE parent_id = ? AND deleted_at IS NULL '
            'UNION ALL SELECT t.id FROM tasks t JOIN d ON t.parent_id = d.id WHERE t.deleted_at IS NULL) '
            'SELECT t.id, t.sync_scope FROM tasks t JOIN d ON d.id = t.id',
            [id],
          );
    if (descendants.length > 1000) {
      throw RepositoryException(
        '$entityType $id has more than 1000 live descendants; delete part of it first',
      );
    }
    final now = _iso();
    for (final row in descendants) {
      _db.raw.execute(
        'UPDATE tasks SET deleted_at = ?, updated_at = ? WHERE id = ?',
        [now, now, row['id']],
      );
    }
    _db.raw.execute(
      'UPDATE $table SET deleted_at = ?, updated_at = ? WHERE id = ?',
      [now, now, id],
    );
    if (root['sync_scope'] != 'synced') {
      return;
    }
    final syncedIds = [
      for (final row in descendants)
        if (row['sync_scope'] == 'synced') row['id'] as String,
    ];
    if (syncedIds.isEmpty) {
      _outbox.recordDelete(
        entityType: entityType,
        entityId: id,
        storedVersion: root['version'] as int,
      );
    } else {
      _outbox.recordDeleteTree(
        entityType: entityType,
        entityId: id,
        storedVersion: root['version'] as int,
        descendantIds: syncedIds,
      );
    }
  }

  // ------------------------------------------------------------- the Trash

  @override
  bool get trashAvailable => _trashSyncs();

  @override
  Future<int> trashTaskTree(String id) async =>
      _run(() => _transaction(() => _trashTree('task', id)));

  @override
  Future<int> trashProjectTree(String id) async =>
      _run(() => _transaction(() => _trashTree('project', id)));

  int _trashTree(String entityType, String id) {
    final table = entityType == 'project' ? 'projects' : 'tasks';
    final rows = _db.raw.select('SELECT * FROM $table WHERE id = ?', [id]);
    if (rows.isEmpty ||
        rows.single['deleted_at'] != null ||
        rows.single['trashed_at'] != null) {
      throw RepositoryException('no live $entityType $id to move to the Trash');
    }
    final root = rows.single;
    if (root['sync_scope'] == 'synced' && !_trashSyncs()) {
      throw const RepositoryException(
        'the server of this account does not support the Trash yet',
      );
    }
    final descendants = entityType == 'project'
        ? _db.raw.select(
            'SELECT id, sync_scope FROM tasks WHERE project_id = ? '
            'AND deleted_at IS NULL AND trashed_at IS NULL',
            [id],
          )
        : _db.raw.select(
            'WITH RECURSIVE d(id) AS ('
            'SELECT id FROM tasks WHERE parent_id = ? AND deleted_at IS NULL AND trashed_at IS NULL '
            'UNION ALL SELECT t.id FROM tasks t JOIN d ON t.parent_id = d.id '
            'WHERE t.deleted_at IS NULL AND t.trashed_at IS NULL) '
            'SELECT t.id, t.sync_scope FROM tasks t JOIN d ON d.id = t.id',
            [id],
          );
    if (descendants.length > 1000) {
      throw RepositoryException(
        '$entityType $id has more than 1000 live descendants; trash part of it first',
      );
    }
    final batch = _ids.nextId();
    final now = _iso();
    for (final row in descendants) {
      _db.raw.execute(
        'UPDATE tasks SET trashed_at = ?, trash_batch_id = ?, updated_at = ? WHERE id = ?',
        [now, batch, now, row['id']],
      );
    }
    _db.raw.execute(
      'UPDATE $table SET trashed_at = ?, trash_batch_id = ?, updated_at = ? WHERE id = ?',
      [now, batch, now, id],
    );
    if (root['sync_scope'] == 'synced') {
      _outbox.recordTrash(
        entityType: entityType,
        entityId: id,
        storedVersion: root['version'] as int,
        batchId: batch,
        descendantIds: [
          for (final row in descendants)
            if (row['sync_scope'] == 'synced') row['id'] as String,
        ],
      );
    }
    return descendants.length + (entityType == 'task' ? 1 : 0);
  }

  @override
  Future<void> restoreTrashEntry(TrashKind kind, String id) async {
    _run(
      () => _transaction(() {
        final entityType = kind == TrashKind.project ? 'project' : 'task';
        final table = kind == TrashKind.project ? 'projects' : 'tasks';
        final rows = _db.raw.select('SELECT * FROM $table WHERE id = ?', [id]);
        if (rows.isEmpty ||
            rows.single['deleted_at'] != null ||
            rows.single['trashed_at'] == null) {
          throw RepositoryException('no $entityType $id in the Trash');
        }
        final root = rows.single;
        final batch = root['trash_batch_id'] as String;
        if (kind == TrashKind.task) {
          final blocked = _blockerOfTask(root);
          if (blocked != null) {
            throw RepositoryException('restore "$blocked" first');
          }
        }
        final now = _iso();
        _db.raw.execute(
          'UPDATE tasks SET trashed_at = NULL, trash_batch_id = NULL, updated_at = ? '
          'WHERE trash_batch_id = ? AND deleted_at IS NULL',
          [now, batch],
        );
        _db.raw.execute(
          'UPDATE $table SET trashed_at = NULL, trash_batch_id = NULL, updated_at = ? WHERE id = ?',
          [now, id],
        );
        if (root['sync_scope'] == 'synced') {
          _outbox.recordRestore(
            entityType: entityType,
            entityId: id,
            storedVersion: root['version'] as int,
            batchId: batch,
          );
        }
      }),
    );
  }

  /// The name of the project or parent task that keeps [task] from coming back
  /// (still trashed, or deleted for good), or null when it can be restored.
  String? _blockerOfTask(Row task) {
    final project = _db.raw.select(
      'SELECT name, trashed_at, deleted_at FROM projects WHERE id = ?',
      [task['project_id']],
    );
    if (project.isNotEmpty &&
        (project.single['trashed_at'] != null ||
            project.single['deleted_at'] != null)) {
      return project.single['name'] as String;
    }
    final parentId = task['parent_id'];
    if (parentId != null) {
      final parent = _db.raw.select(
        'SELECT title, trashed_at, deleted_at, trash_batch_id FROM tasks WHERE id = ?',
        [parentId],
      );
      if (parent.isNotEmpty &&
          (parent.single['trashed_at'] != null ||
              parent.single['deleted_at'] != null) &&
          parent.single['trash_batch_id'] != task['trash_batch_id']) {
        return parent.single['title'] as String;
      }
    }
    return null;
  }

  @override
  Future<List<TrashEntry>> loadTrash() async {
    return _run(() {
      final entries = <TrashEntry>[];
      for (final p in _db.raw.select(
        'SELECT id, name, trash_batch_id, trashed_at FROM projects '
        'WHERE trashed_at IS NOT NULL AND deleted_at IS NULL',
      )) {
        entries.add(
          TrashEntry(
            kind: TrashKind.project,
            id: p['id'] as String,
            title: p['name'] as String,
            batchId: p['trash_batch_id'] as String,
            trashedAt: DateTime.parse(p['trashed_at'] as String),
            taskCount: _batchTaskCount(p['trash_batch_id'] as String),
          ),
        );
      }
      for (final t in _db.raw.select(
        'SELECT t.* FROM tasks t WHERE t.trashed_at IS NOT NULL AND t.deleted_at IS NULL '
        'AND NOT EXISTS (SELECT 1 FROM projects p WHERE p.id = t.project_id '
        'AND p.trash_batch_id = t.trash_batch_id) '
        'AND NOT EXISTS (SELECT 1 FROM tasks par WHERE par.id = t.parent_id '
        'AND par.trash_batch_id = t.trash_batch_id AND par.deleted_at IS NULL)',
      )) {
        final project = _db.raw.select(
          'SELECT name FROM projects WHERE id = ?',
          [t['project_id']],
        );
        entries.add(
          TrashEntry(
            kind: TrashKind.task,
            id: t['id'] as String,
            title: t['title'] as String,
            batchId: t['trash_batch_id'] as String,
            trashedAt: DateTime.parse(t['trashed_at'] as String),
            taskCount: _batchTaskCount(t['trash_batch_id'] as String),
            projectId: t['project_id'] as String,
            projectName: project.isEmpty
                ? null
                : project.single['name'] as String,
            blockedBy: _blockerOfTask(t),
          ),
        );
      }
      entries.sort((a, b) => b.trashedAt.compareTo(a.trashedAt));
      return entries;
    });
  }

  int _batchTaskCount(String batch) =>
      _db.raw.select(
            'SELECT COUNT(*) AS n FROM tasks WHERE trash_batch_id = ? AND deleted_at IS NULL',
            [batch],
          ).single['n']
          as int;

  /// Writes the demo projects and tasks in one transaction, only into an empty
  /// database that was never seeded. Seeded rows are `local_only`: they add no
  /// outbox entries and never synchronize, and neither does anything created
  /// under them later. Returns false, and changes nothing, otherwise.
  Future<bool> seedDemoData({
    required List<Project> projects,
    required List<Task> tasks,
  }) async {
    return _run(
      () => _transaction(() {
        if (_metaValue('demo_seeded') != null || _hasLiveRows()) {
          return false;
        }
        final now = _iso();
        for (final project in projects) {
          _db.raw.execute(
            'INSERT INTO projects (id, owner_id, name, sort_order, version, '
            "sync_scope, created_at, updated_at) VALUES (?, ?, ?, ?, 0, 'local_only', ?, ?)",
            [project.id, ownerId, project.name, project.position, now, now],
          );
        }
        for (final task in tasks) {
          _insertTaskRow(task, now, 'local_only');
        }
        _setMeta('demo_seeded', now);
        return true;
      }),
    );
  }

  /// Creates the default project when the workspace has none and has never had
  /// one. Returns the new project, or null when nothing was created.
  Future<Project?> ensureDefaultProject(String name) async {
    return _run(
      () => _transaction(() {
        if (_metaValue('default_project_created') != null ||
            _hasLiveProjects()) {
          return null;
        }
        final project = Project(id: _ids.nextId(), name: name, position: 0);
        _upsertProject(project);
        _setMeta('default_project_created', _iso());
        return project;
      }),
    );
  }

  // ------------------------------------------------------ internal writes

  void _upsertTask(Task task) {
    final row = _taskRow(task.id);
    final now = _iso();
    if (row == null) {
      final scope = _scopeForNewTask(task);
      _insertTaskRow(task, now, scope);
      if (scope == 'synced') {
        _outbox.recordCreate(
          entityType: 'task',
          entityId: task.id,
          patch: createPatchFromRow('task', _taskRow(task.id)!),
          parentType: task.parentId == null ? 'project' : 'task',
          parentId: task.parentId ?? task.projectId,
        );
      }
      return;
    }
    if (row['deleted_at'] != null) {
      throw RepositoryException('task ${task.id} was deleted');
    }
    if (_sameTask(row, task)) {
      return; // Repeated save of identical content writes nothing.
    }
    if (row['sync_scope'] == 'synced' &&
        task.dueTime != null &&
        task.dueTime!.toHm() != row['due_time'] &&
        !_dueTimeSyncs()) {
      // The time would never leave this device: refuse instead of pretending.
      throw const RepositoryException(
        'the server does not store a due time yet',
      );
    }
    if (row['project_id'] != task.projectId) {
      throw RepositoryException(
        'task ${task.id} cannot move to another project',
      );
    }
    // completed_at is derived: set exactly while the task is done (local time,
    // kept once set), null for every other status including archived.
    final done = task.status == TaskStatus.done;
    final completedAt = done ? ((row['completed_at'] as String?) ?? now) : null;
    final changes = <String, Object?>{};
    if (row['parent_id'] != task.parentId) {
      changes['parent_id'] = task.parentId;
    }
    if (row['title'] != task.title) {
      changes['title'] = task.title;
    }
    if (((row['notes'] as String?) ?? '') != task.notes) {
      changes['notes'] = task.notes;
    }
    if (row['status'] != _statusColumn(task.status)) {
      changes['status'] = _statusColumn(task.status);
    }
    if (row['priority'] != _priorityColumn(task.priority)) {
      changes['priority'] = _priorityColumn(task.priority);
    }
    if (row['due_date'] != task.dueDate?.toIsoString()) {
      changes['due_date'] = task.dueDate?.toIsoString();
    }
    if (row['due_time'] != task.dueTime?.toHm()) {
      changes['due_time'] = task.dueTime?.toHm();
    }
    // The date and the time travel together (see `pairDueTime`): moving the date
    // of a task that has a time sends the time as well, so the server keeps it.
    final paired = Map<String, Object?>.of(
      pairDueTime('task', {
        'due_date': task.dueDate?.toIsoString(),
        'due_time': task.dueTime?.toHm(),
      }, changes),
    );
    changes
      ..clear()
      ..addAll(paired);
    if (!_dueTimeSyncs()) {
      // An older server has no such field: never send it (the time stays local
      // and is cleared with its date).
      changes.remove('due_time');
    }
    if (row['completed_at'] != completedAt) {
      changes['completed_at'] = completedAt;
    }
    if (row['sort_order'] != task.position) {
      changes['sort_order'] = task.position;
    }
    _db.raw.execute(
      'UPDATE tasks SET parent_id = ?, title = ?, notes = ?, '
      'status = ?, priority = ?, due_date = ?, due_time = ?, completed_at = ?, sort_order = ?, '
      'updated_at = ? WHERE id = ?',
      [
        task.parentId,
        task.title,
        task.notes,
        _statusColumn(task.status),
        _priorityColumn(task.priority),
        task.dueDate?.toIsoString(),
        task.dueDate == null ? null : task.dueTime?.toHm(),
        completedAt,
        task.position,
        now,
        task.id,
      ],
    );
    if (row['sync_scope'] == 'synced' && changes.isNotEmpty) {
      _outbox.recordEdit(
        entityType: 'task',
        entityId: task.id,
        patch: changes,
        storedVersion: row['version'] as int,
      );
    }
  }

  /// A new task is synchronized unless its project or parent is `local_only` or
  /// `unclassified`, in which case it inherits that scope (so descendants of demo
  /// data stay local, and nothing is ever sent for a parent the server lacks).
  String _scopeForNewTask(Task task) {
    final project = _db.raw.select(
      'SELECT sync_scope FROM projects WHERE id = ?',
      [task.projectId],
    );
    if (project.isEmpty) {
      throw RepositoryException('unknown project ${task.projectId}');
    }
    final projectScope = project.single['sync_scope'] as String;
    if (projectScope != 'synced') {
      return projectScope;
    }
    final parentId = task.parentId;
    if (parentId != null) {
      final parent = _taskRow(parentId);
      if (parent != null && parent['sync_scope'] != 'synced') {
        return parent['sync_scope'] as String;
      }
    }
    return 'synced';
  }

  void _insertTaskRow(Task task, String now, String scope) {
    _db.raw.execute(
      'INSERT INTO tasks (id, project_id, owner_id, parent_id, title, notes, '
      'status, priority, due_date, due_time, completed_at, sort_order, version, sync_scope, '
      'created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, ?, ?, ?)',
      [
        task.id,
        task.projectId,
        ownerId,
        task.parentId,
        task.title,
        task.notes,
        _statusColumn(task.status),
        _priorityColumn(task.priority),
        task.dueDate?.toIsoString(),
        task.dueDate == null ? null : task.dueTime?.toHm(),
        task.status == TaskStatus.done ? now : null,
        task.position,
        scope,
        now,
        now,
      ],
    );
  }

  void _upsertProject(Project project) {
    final now = _iso();
    final existing = _db.raw.select(
      'SELECT version, sync_scope FROM projects WHERE id = ?',
      [project.id],
    );
    if (existing.isEmpty) {
      _db.raw.execute(
        'INSERT INTO projects (id, owner_id, name, sort_order, version, sync_scope, '
        "created_at, updated_at) VALUES (?, ?, ?, ?, 0, 'synced', ?, ?)",
        [project.id, ownerId, project.name, project.position, now, now],
      );
      _outbox.recordCreate(
        entityType: 'project',
        entityId: project.id,
        patch: {'name': project.name, 'sort_order': project.position},
      );
      return;
    }
    final current = _db.raw.select(
      'SELECT name, sort_order FROM projects WHERE id = ?',
      [project.id],
    ).single;
    final changes = <String, Object?>{};
    if (current['name'] != project.name) {
      changes['name'] = project.name;
    }
    if (current['sort_order'] != project.position) {
      changes['sort_order'] = project.position;
    }
    _db.raw.execute(
      'UPDATE projects SET name = ?, sort_order = ?, updated_at = ? '
      'WHERE id = ?',
      [project.name, project.position, now, project.id],
    );
    if (existing.single['sync_scope'] == 'synced') {
      _outbox.recordEdit(
        entityType: 'project',
        entityId: project.id,
        patch: changes,
        storedVersion: existing.single['version'] as int,
      );
    }
  }

  // ------------------------------------------------------------ helpers

  Map<String, Object?>? _taskRow(String id) {
    final rows = _db.raw.select('SELECT * FROM tasks WHERE id = ?', [id]);
    if (rows.isEmpty) {
      return null;
    }
    return {for (final key in rows.single.keys) key: rows.single[key]};
  }

  bool _sameTask(Map<String, Object?> row, Task task) {
    return row['project_id'] == task.projectId &&
        row['parent_id'] == task.parentId &&
        row['title'] == task.title &&
        (row['notes'] ?? '') == task.notes &&
        row['status'] == _statusColumn(task.status) &&
        row['priority'] == _priorityColumn(task.priority) &&
        row['due_date'] == task.dueDate?.toIsoString() &&
        row['due_time'] == task.dueTime?.toHm() &&
        row['sort_order'] == task.position;
  }

  bool _hasLiveRows() {
    final rows = _db.raw.select(
      'SELECT (SELECT COUNT(*) FROM tasks WHERE deleted_at IS NULL) + '
      '(SELECT COUNT(*) FROM projects WHERE deleted_at IS NULL) AS n',
    );
    return (rows.single['n'] as int) > 0;
  }

  bool _hasLiveProjects() {
    final rows = _db.raw.select(
      'SELECT COUNT(*) AS n FROM projects WHERE deleted_at IS NULL',
    );
    return (rows.single['n'] as int) > 0;
  }

  String? _metaValue(String key) {
    final rows = _db.raw.select('SELECT value FROM meta WHERE key = ?', [key]);
    return rows.isEmpty ? null : rows.single['value'] as String;
  }

  void _setMeta(String key, String value) {
    _db.raw.execute(
      'INSERT INTO meta (key, value) VALUES (?, ?) '
      'ON CONFLICT (key) DO UPDATE SET value = excluded.value',
      [key, value],
    );
  }

  String _iso() => _now().toUtc().toIso8601String();

  T _transaction<T>(T Function() body) {
    final raw = _db.raw;
    raw.execute('BEGIN IMMEDIATE;');
    try {
      final result = body();
      raw.execute('COMMIT;');
      return result;
    } catch (_) {
      if (!raw.autocommit) {
        raw.execute('ROLLBACK;');
      }
      rethrow;
    }
  }

  T _run<T>(T Function() body) {
    try {
      return body();
    } on SqliteException catch (error) {
      throw RepositoryException(error.message);
    }
  }
}

String _statusColumn(TaskStatus status) => switch (status) {
  TaskStatus.open => 'open',
  TaskStatus.inProgress => 'in_progress',
  TaskStatus.review => 'review',
  TaskStatus.done => 'done',
  TaskStatus.archived => 'archived',
};

String _priorityColumn(TaskPriority priority) => switch (priority) {
  TaskPriority.none => 'none',
  TaskPriority.low => 'low',
  TaskPriority.medium => 'medium',
  TaskPriority.high => 'high',
};

TaskStatus _statusFromColumn(String value) => switch (value) {
  'open' => TaskStatus.open,
  'in_progress' => TaskStatus.inProgress,
  'review' => TaskStatus.review,
  'done' => TaskStatus.done,
  'archived' => TaskStatus.archived,
  _ => throw RepositoryException('unknown stored status "$value"'),
};

TaskPriority _priorityFromColumn(String value) => switch (value) {
  'none' => TaskPriority.none,
  'low' => TaskPriority.low,
  'medium' => TaskPriority.medium,
  'high' => TaskPriority.high,
  _ => throw RepositoryException('unknown stored priority "$value"'),
};

CalendarDate? _dateFromColumn(String? value) {
  if (value == null) {
    return null;
  }
  final parts = value.split('-');
  return CalendarDate(
    int.parse(parts[0]),
    int.parse(parts[1]),
    int.parse(parts[2]),
  );
}

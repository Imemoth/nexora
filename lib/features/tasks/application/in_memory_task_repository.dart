import 'package:nexora/features/tasks/domain/project.dart';
import 'package:nexora/features/tasks/domain/task.dart';
import 'package:nexora/features/tasks/domain/trash_entry.dart';

import 'repository_exception.dart';
import 'task_repository.dart';

/// Phase 1 storage. Data lives only as long as the process.
final class InMemoryTaskRepository
    implements TaskRepository, ProjectStore, TreeDeleter, TrashStore {
  InMemoryTaskRepository({
    required List<Project> projects,
    required List<Task> tasks,
  }) : _projects = List<Project>.of(projects),
       _tasks = {for (final task in tasks) task.id: task};

  final List<Project> _projects;
  final Map<String, Task> _tasks;
  final List<Task> _savedTasks = [];

  /// When true, the next load (of projects or tasks) throws once.
  bool failNextLoad = false;

  /// When true, the next save throws once and stores nothing.
  bool failNextSave = false;

  /// Runs inside [saveTask] before the write. Lets tests simulate a user
  /// edit arriving while a save is in flight.
  void Function()? beforeSave;

  /// Every successful save, in order.
  List<Task> get savedTasks => List<Task>.unmodifiable(_savedTasks);

  @override
  Future<List<Project>> loadProjects() async {
    _consumeLoadFailure();
    return List<Project>.of(_projects);
  }

  @override
  Future<List<Task>> loadTasks() async {
    _consumeLoadFailure();
    return List<Task>.of(_tasks.values);
  }

  @override
  Future<void> saveTask(Task task) async {
    if (failNextSave) {
      failNextSave = false;
      throw const RepositoryException('simulated save failure');
    }
    beforeSave?.call();
    _tasks[task.id] = task;
    _savedTasks.add(task);
  }

  @override
  Future<void> saveProject(Project project) async {
    if (failNextSave) {
      failNextSave = false;
      throw const RepositoryException('simulated save failure');
    }
    final index = _projects.indexWhere((p) => p.id == project.id);
    if (index < 0) {
      _projects.add(project);
    } else {
      _projects[index] = project;
    }
  }

  /// When true, the next delete throws once and changes nothing.
  bool failNextDelete = false;

  @override
  Future<void> softDeleteTaskTree(String id) async {
    if (failNextDelete) {
      failNextDelete = false;
      throw const RepositoryException('simulated delete failure');
    }
    if (_dropTrashed(TrashKind.task, id)) {
      return;
    }
    if (!_tasks.containsKey(id)) {
      throw const RepositoryException('no live task to delete');
    }
    final doomed = <String>{id};
    var grew = true;
    while (grew) {
      grew = false;
      for (final task in _tasks.values) {
        if (task.parentId != null &&
            doomed.contains(task.parentId) &&
            doomed.add(task.id)) {
          grew = true;
        }
      }
    }
    doomed.forEach(_tasks.remove);
  }

  @override
  Future<void> softDeleteProjectTree(String id) async {
    if (failNextDelete) {
      failNextDelete = false;
      throw const RepositoryException('simulated delete failure');
    }
    if (_dropTrashed(TrashKind.project, id)) {
      return;
    }
    if (!_projects.any((p) => p.id == id)) {
      throw const RepositoryException('no live project to delete');
    }
    _tasks.removeWhere((_, task) => task.projectId == id);
    _projects.removeWhere((p) => p.id == id);
  }

  // ------------------------------------------------------------- the Trash

  final List<_TrashBatch> _trash = [];
  int _batchCounter = 0;

  /// Whether moving to the Trash is possible (tests switch it off to mimic a
  /// server without the Trash).
  bool trashIsAvailable = true;

  @override
  bool get trashAvailable => trashIsAvailable;

  @override
  Future<int> trashTaskTree(String id) async {
    final root = _tasks[id];
    if (root == null) {
      throw const RepositoryException('no live task to move to the Trash');
    }
    final moved = <Task>[root];
    var grew = true;
    while (grew) {
      grew = false;
      for (final task in _tasks.values) {
        if (task.parentId != null &&
            moved.any((m) => m.id == task.parentId) &&
            !moved.any((m) => m.id == task.id)) {
          moved.add(task);
          grew = true;
        }
      }
    }
    for (final task in moved) {
      _tasks.remove(task.id);
    }
    _trash.add(
      _TrashBatch('batch-${_batchCounter++}', TrashKind.task, id, null, moved),
    );
    return moved.length;
  }

  @override
  Future<int> trashProjectTree(String id) async {
    final index = _projects.indexWhere((p) => p.id == id);
    if (index < 0) {
      throw const RepositoryException('no live project to move to the Trash');
    }
    final project = _projects.removeAt(index);
    final moved = [
      for (final t in _tasks.values)
        if (t.projectId == id) t,
    ];
    for (final t in moved) {
      _tasks.remove(t.id);
    }
    _trash.add(
      _TrashBatch(
        'batch-${_batchCounter++}',
        TrashKind.project,
        id,
        project,
        moved,
      ),
    );
    return moved.length;
  }

  @override
  Future<List<TrashEntry>> loadTrash() async => [
    for (final b in _trash.reversed)
      TrashEntry(
        kind: b.kind,
        id: b.rootId,
        title: b.project?.name ?? b.tasks.first.title,
        batchId: b.id,
        trashedAt: DateTime.utc(
          2026,
          1,
          1,
        ).add(Duration(minutes: _trash.indexOf(b))),
        taskCount: b.tasks.length,
        projectId: b.kind == TrashKind.task ? b.tasks.first.projectId : null,
        projectName: b.kind == TrashKind.task
            ? _projects
                  .where((p) => p.id == b.tasks.first.projectId)
                  .map((p) => p.name)
                  .firstOrNull
            : null,
        blockedBy:
            b.kind == TrashKind.task &&
                !_projects.any((p) => p.id == b.tasks.first.projectId)
            ? 'its project'
            : null,
      ),
  ];

  @override
  Future<void> restoreTrashEntry(TrashKind kind, String id) async {
    final batch = _trash
        .where((b) => b.kind == kind && b.rootId == id)
        .firstOrNull;
    if (batch == null) {
      throw const RepositoryException('not in the Trash');
    }
    if (kind == TrashKind.task &&
        !_projects.any((p) => p.id == batch.tasks.first.projectId)) {
      throw const RepositoryException('restore the project first');
    }
    _trash.remove(batch);
    if (batch.project != null) {
      _projects.add(batch.project!);
    }
    for (final task in batch.tasks) {
      _tasks[task.id] = task;
    }
  }

  /// Deleting a Trash entry for good removes it from the Trash.
  bool _dropTrashed(TrashKind kind, String id) {
    final before = _trash.length;
    _trash.removeWhere((b) => b.kind == kind && b.rootId == id);
    return _trash.length != before;
  }

  void _consumeLoadFailure() {
    if (failNextLoad) {
      failNextLoad = false;
      throw const RepositoryException('simulated load failure');
    }
  }
}

final class _TrashBatch {
  _TrashBatch(this.id, this.kind, this.rootId, this.project, this.tasks);

  final String id;
  final TrashKind kind;
  final String rootId;
  final Project? project;
  final List<Task> tasks;
}

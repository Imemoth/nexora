import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexora/core/ids/random_id_generator.dart';
import 'package:nexora/features/sync/sync_engine.dart';
import 'package:nexora/features/sync/sync_status.dart';
import 'package:nexora/features/sync/sync_transport.dart';
import 'package:nexora/features/tasks/application/repository_exception.dart';
import 'package:nexora/features/tasks/data/local_database.dart';
import 'package:nexora/features/tasks/data/outbox_store.dart';
import 'package:nexora/features/tasks/data/pull_applier.dart';
import 'package:nexora/features/tasks/data/sqlite_task_repository.dart';
import 'package:nexora/features/tasks/data/sync_state_store.dart';
import 'package:nexora/features/tasks/domain/task_status.dart';
import 'package:nexora/features/tasks/domain/trash_entry.dart';
import 'package:nexora/features/tasks/domain/project.dart';

import '../support/task_fixtures.dart';
import 'pg_harness.dart';

/// The recoverable Trash across two clients, the real client storage and engine, and the real
/// migrated server on a disposable PostgreSQL (ADR 0005). Skipped unless NEXORA_E2E_PG=1.
/// Never touches a hosted project.
late String _database;
late Directory _dir;
final _ids = RandomIdGenerator();
String _id() => _ids.nextId();
var _files = 0;

DateTime _clock() => DateTime.utc(2026, 11, 16, 10);

final class _Node {
  _Node(this.path, this.db, this.repo, this.outbox, this.state, this.engine);

  final String path;
  final LocalDatabase db;
  final SqliteTaskRepository repo;
  final OutboxStore outbox;
  final SyncStateStore state;
  final SyncEngine engine;

  Map<String, Object?> task(String id) => {
    for (final r in db.raw.select('SELECT * FROM tasks WHERE id = ?', [id]))
      for (final k in r.keys) k: r[k],
  };

  List<String> pendingPatches() => [
    for (final r in db.raw.select(
      "SELECT payload_json FROM sync_outbox WHERE state = 'pending' ORDER BY rowid",
    ))
      r['payload_json'] as String,
  ];
}

_Node _node(SyncTransport transport, String user, {String? path}) {
  _files++;
  final file = path ?? '${_dir.path}${Platform.pathSeparator}n$_files.db';
  final db = LocalDatabase.open(file);
  addTearDown(() {
    try {
      db.close();
    } on Object {
      // closed by the test
    }
  });
  final state = SyncStateStore(db, now: _clock);
  final repo = SqliteTaskRepository(
    db,
    ownerId: 'local-$_files',
    now: _clock,
    ids: RandomIdGenerator(),
    // exactly what the runtime does: follow what the server reported
    dueTimeSyncs: () => state.serverSupportsDueTime,
    trashSyncs: () => state.serverSupportsTrash,
  );
  final outbox = OutboxStore(db, ids: RandomIdGenerator(), now: _clock);
  final engine = SyncEngine(
    transport: transport,
    outbox: outbox,
    state: state,
    pull: PullApplier(db, now: _clock),
    userId: () async => user,
    ids: RandomIdGenerator(),
    enabled: true,
    config: const SyncEngineConfig(),
    sleep: (d) async {},
  );
  return _Node(file, db, repo, outbox, state, engine);
}

Future<String> _newUser() async {
  final id = _id();
  await mustPsql(_database, "insert into auth.users(id) values ('$id');");
  return id;
}

PsqlTransport _transport(String user) =>
    PsqlTransport(database: _database, userId: user);
Future<String> _q(String sql) => mustPsql(_database, sql);

Future<void> _converge(List<_Node> nodes) async {
  for (var round = 0; round < 2; round++) {
    for (final n in nodes) {
      final status = await n.engine.syncNow();
      expect(status.phase, SyncPhase.idle, reason: 'converge: ${status.code}');
    }
  }
}

Future<(_Node, _Node, String, String)> _pair() async {
  final user = await _newUser();
  final a = _node(_transport(user), user);
  final b = _node(_transport(user), user);
  final p = _id();
  await a.engine.syncNow(); // learns what the server understands
  await b.engine.syncNow();
  await a.repo.saveProject(Project(id: p, name: 'Home', position: 0));
  return (a, b, user, p);
}

Future<Set<String>> _live(_Node n) async => {
  for (final t in await n.repo.loadTasks()) t.id,
};

void main() {
  setUpAll(() async {
    if (e2eEnabled) {
      _database = await createE2eDatabase();
    }
  });
  tearDownAll(() async {
    if (e2eEnabled) {
      await dropE2eDatabase(_database);
    }
  });
  setUp(() => _dir = Directory.systemTemp.createTempSync('nexora-trash-'));
  tearDown(() => _dir.deleteSync(recursive: true));
  final skip = e2eEnabled
      ? null
      : 'set NEXORA_E2E_PG=1 with a PostgreSQL server';

  test('the client learns that the server has the Trash', () async {
    final user = await _newUser();
    final a = _node(_transport(user), user);
    expect(a.state.serverSupportsTrash, isFalse);
    await a.engine.syncNow();
    expect(a.state.serverSupportsTrash, isTrue);
  }, skip: skip);

  test('trash on A reaches B, restore on B reaches A, same ids', () async {
    final (a, b, _, p) = await _pair();
    final root = _id();
    final kid = _id();
    await a.repo.saveTask(makeTask(id: root, projectId: p, title: 'Root'));
    await a.repo.saveTask(
      makeTask(id: kid, projectId: p, parentId: root, title: 'Kid'),
    );
    await _converge([a, b]);
    expect(await _live(b), {root, kid});

    await a.repo.trashTaskTree(root);
    await _converge([a, b]);
    expect(await _live(b), isEmpty);
    final trashB = await b.repo.loadTrash();
    expect(trashB.single.id, root);
    expect(trashB.single.taskCount, 2);
    expect(
      await _q(
        "select count(*) from public.tasks where project_id = '$p' and trashed_at is not null",
      ),
      '2',
    );
    expect(
      await _q(
        "select count(*) from public.tasks where project_id = '$p' and deleted_at is not null",
      ),
      '0',
    );

    await b.repo.restoreTrashEntry(TrashKind.task, root);
    await _converge([a, b]);
    expect(await _live(a), {root, kid});
    expect(await _live(b), {root, kid});
    expect(
      await _q(
        "select count(*) from public.tasks where project_id = '$p' and trashed_at is not null",
      ),
      '0',
    );
    expect(await a.repo.loadTrash(), isEmpty);
  }, skip: skip);

  test(
    'a project restores with the same ids; an earlier separate trash stays',
    () async {
      final (a, b, _, p) = await _pair();
      final solo = _id();
      final t1 = _id();
      final arch = _id();
      await a.repo.saveTask(makeTask(id: solo, projectId: p, title: 'Solo'));
      await a.repo.saveTask(makeTask(id: t1, projectId: p, title: 'T1'));
      await a.repo.saveTask(
        makeTask(
          id: arch,
          projectId: p,
          title: 'Arch',
          status: TaskStatus.archived,
        ),
      );
      await _converge([a, b]);
      await a.repo.trashTaskTree(solo);
      await _converge([a, b]);
      await a.repo.trashProjectTree(p);
      await _converge([a, b]);
      expect(await _live(b), isEmpty);
      final trashB = await b.repo.loadTrash();
      expect(trashB.map((e) => e.id).toSet(), {p, solo});

      await b.repo.restoreTrashEntry(TrashKind.project, p);
      await _converge([a, b]);
      expect(await _live(a), {t1, arch});
      expect(await _live(b), {t1, arch});
      expect(
        (await a.repo.loadTasks()).firstWhere((t) => t.id == arch).status,
        TaskStatus.archived,
      );
      expect((await a.repo.loadTrash()).map((e) => e.id), [solo]);
    },
    skip: skip,
  );

  test('a subtask added on another device meanwhile makes the trash a visible conflict', () async {
    final (a, b, _, p) = await _pair();
    final root = _id();
    await a.repo.saveTask(makeTask(id: root, projectId: p, title: 'Root'));
    await _converge([a, b]);
    // B adds a child and syncs; A trashes from its older knowledge.
    final late = _id();
    await b.repo.saveTask(
      makeTask(id: late, projectId: p, parentId: root, title: 'Late'),
    );
    await b.engine.syncNow();
    await a.repo.trashTaskTree(root);
    final status = await a.engine.syncNow();
    expect(status.openConflicts, greaterThan(0));
    // Nothing is trashed on the server, and A can take the server state.
    expect(
      await _q(
        "select count(*) from public.tasks where project_id = '$p' and trashed_at is not null",
      ),
      '0',
    );
    final conflict = a.outbox.conflictsNeedingAction().single;
    expect(conflict['kind'], 'parent_has_live_children');
    a.outbox.resolveConflictUseServer(conflict['id'] as String);
    expect(await _live(a), contains(root));
  }, skip: skip);

  test('deleting for good from the Trash is permanent and cannot be restored', () async {
    final (a, b, _, p) = await _pair();
    final root = _id();
    await a.repo.saveTask(makeTask(id: root, projectId: p, title: 'Root'));
    await _converge([a, b]);
    await a.repo.trashTaskTree(root);
    await _converge([a, b]);
    await b.repo.softDeleteTaskTree(root);
    await _converge([a, b]);
    expect(
      await _q(
        "select count(*) from public.tasks where project_id = '$p' and deleted_at is not null",
      ),
      '1',
    );
    expect(await a.repo.loadTrash(), isEmpty);
    expect(await b.repo.loadTrash(), isEmpty);
    await expectLater(
      a.repo.restoreTrashEntry(TrashKind.task, root),
      throwsA(isA<RepositoryException>()),
    );
  }, skip: skip);

  test('an old client sees trashed items as live, is refused when it edits, and its edit never revives them', () async {
    final (a, b, user, p) = await _pair();
    final t = _id();
    await a.repo.saveTask(makeTask(id: t, projectId: p, title: 'Item'));
    await _converge([a, b]);
    await a.repo.trashTaskTree(t);
    await _converge([a, b]);
    // An old client pushes an update of the trashed task (it knows no Trash).
    final old = _transport(user);
    final device = _id();
    await old.registerDevice(device);
    final version = await _q(
      "select version from public.tasks where id = '$t'",
    );
    final results = await old.push(device, [
      {
        'operation_id': _id(),
        'entity_type': 'task',
        'entity_id': t,
        'op_type': 'update',
        'base_version': int.parse(version),
        'patch': {'title': 'edited by an old client'},
      },
    ]);
    final result = results.single! as Map;
    expect(result['status'], 'conflict');
    expect((result['conflict'] as Map)['kind'], 'edit_deleted');
    expect(await _q("select title from public.tasks where id = '$t'"), 'Item');
    expect(
      await _q(
        "select trashed_at is not null from public.tasks where id = '$t'",
      ),
      't',
    );
  }, skip: skip);

  test('against a server without the Trash feature nothing is moved', () async {
    final user = await _newUser();
    final a = _node(_transport(user), user);
    // Never synced: the feature list is unknown, so the client refuses.
    final p = _id();
    await a.repo.saveProject(Project(id: p, name: 'Home', position: 0));
    final t = _id();
    await a.repo.saveTask(makeTask(id: t, projectId: p, title: 'T'));
    expect(a.repo.trashAvailable, isFalse);
    await expectLater(
      a.repo.trashTaskTree(t),
      throwsA(isA<RepositoryException>()),
    );
  }, skip: skip);
}

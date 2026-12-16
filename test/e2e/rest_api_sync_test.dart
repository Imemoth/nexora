import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexora/core/ids/random_id_generator.dart';
import 'package:nexora/features/sync/sync_engine.dart';
import 'package:nexora/features/sync/sync_status.dart';
import 'package:nexora/features/sync/sync_transport.dart';
import 'package:nexora/features/tasks/data/local_database.dart';
import 'package:nexora/features/tasks/data/outbox_store.dart';
import 'package:nexora/features/tasks/data/pull_applier.dart';
import 'package:nexora/features/tasks/data/sqlite_task_repository.dart';
import 'package:nexora/features/tasks/data/sync_state_store.dart';
import 'package:nexora/features/tasks/domain/project.dart';
import 'package:nexora/features/tasks/domain/task.dart';

import '../support/task_fixtures.dart';
import 'pg_harness.dart';

/// REST API v1 x the desktop engine x the recoverable Trash, on a disposable PostgreSQL built from every migration in
/// filename order (REST API, Trash, REST/Trash). The REST side calls the real `nexora_rest.*` write functions as the
/// `nexora_api` runtime role with the account's claims (the HTTP layer is covered by api/test). The desktop side is the real
/// client storage and sync engine. Synthetic data only. Skipped unless NEXORA_E2E_PG=1; never touches a hosted project.
late String _database;
late Directory _dir;
final _ids = RandomIdGenerator();
String _id() => _ids.nextId();
var _files = 0;

DateTime _clock() => DateTime.utc(2026, 11, 16, 10);

final class _Node {
  _Node(this.db, this.repo, this.engine);
  final LocalDatabase db;
  final SqliteTaskRepository repo;
  final SyncEngine engine;

  Future<Task?> task(String id) async {
    for (final t in await repo.loadTasks()) {
      if (t.id == id) return t;
    }
    return null;
  }
}

_Node _node(SyncTransport transport, String user) {
  _files++;
  final db = LocalDatabase.open(
    '${_dir.path}${Platform.pathSeparator}n$_files.db',
  );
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
    dueTimeSyncs: () => state.serverSupportsDueTime,
    trashSyncs: () => state.serverSupportsTrash,
  );
  final engine = SyncEngine(
    transport: transport,
    outbox: OutboxStore(db, ids: RandomIdGenerator(), now: _clock),
    state: state,
    pull: PullApplier(db, now: _clock),
    userId: () async => user,
    ids: RandomIdGenerator(),
    enabled: true,
    config: const SyncEngineConfig(),
    sleep: (d) async {},
  );
  return _Node(db, repo, engine);
}

Future<String> _newUser() async {
  final id = _id();
  await mustPsql(_database, "insert into auth.users(id) values ('$id');");
  return id;
}

Future<String> _q(String sql) => mustPsql(_database, sql);

/// One REST write function call as the API runtime role for [user]. Returns (stdout line, stderr).
Future<(Map<String, Object?>?, String)> _rest(String user, String call) async {
  final claims = jsonEncode({'sub': user, 'role': 'authenticated'});
  final result = await runPsql(
    _database,
    'begin;\n'
    "select set_config('request.jwt.claims', \$nx\$$claims\$nx\$, true);\n"
    'set session authorization nexora_api;\n'
    'select $call;\n'
    'reset session authorization;\n'
    'commit;\n',
  );
  if (result.exitCode != 0) return (null, result.stderr);
  final line = result.stdout
      .split('\n')
      .where((l) => l.trim().startsWith('{'))
      .lastOrNull;
  return (
    line == null ? null : jsonDecode(line) as Map<String, Object?>,
    result.stderr,
  );
}

String _lit(String s) => '\$nx\$$s\$nx\$';
Future<int> _version(String table, String id) async =>
    int.parse(await _q("select version from public.$table where id = '$id'"));

Future<void> _sync(_Node n) async {
  final status = await n.engine.syncNow();
  expect(status.phase, SyncPhase.idle, reason: 'sync: ${status.code}');
}

Future<(_Node, String, String)> _desktop() async {
  final user = await _newUser();
  final a = _node(PsqlTransport(database: _database, userId: user), user);
  final p = _id();
  await a.engine.syncNow();
  await a.repo.saveProject(Project(id: p, name: 'Home', position: 0));
  await _sync(a);
  return (a, user, p);
}

void main() {
  setUpAll(() async {
    if (e2eEnabled) _database = await createE2eDatabase();
  });
  tearDownAll(() async {
    if (e2eEnabled) await dropE2eDatabase(_database);
  });
  setUp(() => _dir = Directory.systemTemp.createTempSync('nexora-rest-'));
  tearDown(() => _dir.deleteSync(recursive: true));
  final skip = e2eEnabled
      ? null
      : 'set NEXORA_E2E_PG=1 with a PostgreSQL server';

  test('a REST create and a REST patch appear in the desktop after a sync', () async {
    final (a, user, p) = await _desktop();
    final (created, err) = await _rest(
      user,
      "nexora_rest.task_create(null, 'client-1', 'key-1', sha256('h'::bytea), ${_lit('{"project_id":"$p","title":"From REST"}')}::jsonb)",
    );
    expect(created, isNotNull, reason: err);
    final id = (created!['row']! as Map)['id']! as String;
    await _sync(a);
    expect((await a.task(id))?.title, 'From REST');

    final v = await _version('tasks', id);
    final (patched, err2) = await _rest(
      user,
      "nexora_rest.task_update(null, '$id', '\"task-v1-$v\"', ${_lit('{"title":"REST edit","priority":"high"}')}::jsonb)",
    );
    expect(patched, isNotNull, reason: err2);
    await _sync(a);
    final t = await a.task(id);
    expect(t?.title, 'REST edit');
    expect(t?.priority.name, 'high');
  }, skip: skip);

  test('desktop trash: REST sees nothing to write; after the restore REST writes reach the desktop; the Trash stays empty', () async {
    final (a, user, p) = await _desktop();
    final id = _id();
    await a.repo.saveTask(makeTask(id: id, projectId: p, title: 'Mine'));
    await _sync(a);
    await a.repo.trashTaskTree(id);
    await _sync(a);
    expect(await a.task(id), isNull);
    final v = await _version('tasks', id);

    final (r1, e1) = await _rest(
      user,
      "nexora_rest.task_update(null, '$id', '\"task-v1-$v\"', ${_lit('{"title":"REST"}')}::jsonb)",
    );
    expect(r1, isNull);
    expect(e1, contains('not_found'));
    final (r2, e2) = await _rest(
      user,
      "nexora_rest.task_delete(null, '$id', '\"task-v1-$v\"')",
    );
    expect(r2, isNull);
    expect(e2, contains('not_found'));
    expect(
      await _q(
        "select (deleted_at is null and trashed_at is not null)::text from public.tasks where id = '$id'",
      ),
      'true',
    );
    expect(
      (await a.repo.loadTrash()).single.id,
      id,
      reason: 'still in the Trash after the rejected REST calls',
    );

    await a.repo.restoreTrashEntry((await a.repo.loadTrash()).single.kind, id);
    await _sync(a);
    expect((await a.task(id))?.title, 'Mine');
    final v2 = await _version('tasks', id);
    final (r3, e3) = await _rest(
      user,
      "nexora_rest.task_update(null, '$id', '\"task-v1-$v2\"', ${_lit('{"title":"REST after restore"}')}::jsonb)",
    );
    expect(r3, isNotNull, reason: e3);
    await _sync(a);
    expect((await a.task(id))?.title, 'REST after restore');
    expect(await a.repo.loadTrash(), isEmpty);
    expect(
      await _q(
        "select (trashed_at is null)::text from public.tasks where id = '$id'",
      ),
      'true',
    );
  }, skip: skip);

  test('a REST delete is a permanent tombstone the desktop applies; it never enters the Trash', () async {
    final (a, user, p) = await _desktop();
    final id = _id();
    await a.repo.saveTask(makeTask(id: id, projectId: p, title: 'Doomed'));
    await _sync(a);
    final v = await _version('tasks', id);
    final (r, e) = await _rest(
      user,
      "nexora_rest.task_delete(null, '$id', '\"task-v1-$v\"')",
    );
    expect(r, isNotNull, reason: e);
    await _sync(a);
    expect(await a.task(id), isNull);
    expect(await a.repo.loadTrash(), isEmpty);
    expect(
      await _q(
        "select (deleted_at is not null and trashed_at is null)::text from public.tasks where id = '$id'",
      ),
      'true',
    );
  }, skip: skip);
}

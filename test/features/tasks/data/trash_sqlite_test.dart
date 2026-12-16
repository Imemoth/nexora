import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexora/features/tasks/application/repository_exception.dart';
import 'package:nexora/features/tasks/data/local_database.dart';
import 'package:nexora/features/tasks/data/outbox_store.dart';
import 'package:nexora/features/tasks/data/sqlite_task_repository.dart';
import 'package:nexora/features/tasks/domain/project.dart';
import 'package:nexora/features/tasks/domain/task_status.dart';
import 'package:nexora/features/tasks/domain/trash_entry.dart';

import '../../../support/sequential_id_generator.dart';
import '../../../support/task_fixtures.dart';

/// The recoverable Trash over a real SQLite file (ADR 0005): a separate state,
/// same ids on restore, exact batch membership, one operation per action.
void main() {
  late Directory dir;
  late LocalDatabase db;
  late SqliteTaskRepository repo;
  var supported = true;

  setUp(() async {
    supported = true;
    dir = Directory.systemTemp.createTempSync('nexora-trash-test-');
    db = LocalDatabase.open('${dir.path}${Platform.pathSeparator}t.db');
    final ids = SequentialIdGenerator([for (var i = 0; i < 500; i++) 'b-$i']);
    repo = SqliteTaskRepository(
      db,
      ownerId: 'owner',
      ids: ids,
      trashSyncs: () => supported,
    );
    await repo.saveProject(const Project(id: 'p1', name: 'Home', position: 0));
    await repo.saveProject(const Project(id: 'p2', name: 'Work', position: 1));
    await repo.saveTask(makeTask(id: 'root', title: 'Root'));
    await repo.saveTask(makeTask(id: 'kid', parentId: 'root', title: 'Kid'));
    await repo.saveTask(makeTask(id: 'solo', title: 'Solo'));
    await repo.saveTask(
      makeTask(id: 'arch', title: 'Archived', status: TaskStatus.archived),
    );
    await repo.saveTask(makeTask(id: 'w1', projectId: 'p2', title: 'Work 1'));
  });

  tearDown(() {
    db.close();
    dir.deleteSync(recursive: true);
  });

  Future<Set<String>> liveIds() async => {
    for (final t in await repo.loadTasks()) t.id,
  };

  List<Map<String, Object?>> ops(String type) => db.raw
      .select('SELECT * FROM sync_outbox WHERE op_type = ? ORDER BY seq', [
        type,
      ])
      .map((r) => {for (final k in r.keys) k: r[k]})
      .toList();

  test(
    'a task tree leaves the live lists and shows as one Trash entry',
    () async {
      final moved = await repo.trashTaskTree('root');
      expect(moved, 2);
      expect(await liveIds(), {'solo', 'arch', 'w1'});
      final trash = await repo.loadTrash();
      expect(trash, hasLength(1));
      expect(trash.single.kind, TrashKind.task);
      expect(trash.single.id, 'root');
      expect(trash.single.taskCount, 2);
      expect(trash.single.projectName, 'Home');
      expect(trash.single.canRestore, isTrue);
      // Not a tombstone: the rows are still there and not deleted.
      expect(
        db.raw
            .select(
              "SELECT COUNT(*) AS n FROM tasks WHERE deleted_at IS NOT NULL",
            )
            .single['n'],
        0,
      );
    },
  );

  test(
    'restore brings back the same ids, parents and archived state',
    () async {
      await repo.trashProjectTree('p1');
      final entry = (await repo.loadTrash()).single;
      expect(entry.kind, TrashKind.project);
      expect(entry.taskCount, 4);
      await repo.restoreTrashEntry(TrashKind.project, 'p1');
      expect(await liveIds(), {'root', 'kid', 'solo', 'arch', 'w1'});
      final tasks = {for (final t in await repo.loadTasks()) t.id: t};
      expect(tasks['kid']!.parentId, 'root');
      expect(tasks['arch']!.status, TaskStatus.archived);
      expect(await repo.loadTrash(), isEmpty);
    },
  );

  test('items trashed on their own earlier stay in the Trash', () async {
    await repo.trashTaskTree('solo');
    await repo.trashProjectTree('p1');
    final trash = await repo.loadTrash();
    // The project and the earlier task are separate entries.
    expect(trash.map((e) => (e.kind, e.id)).toSet(), {
      (TrashKind.project, 'p1'),
      (TrashKind.task, 'solo'),
    });
    final solo = trash.firstWhere((e) => e.id == 'solo');
    expect(solo.canRestore, isFalse);
    expect(solo.blockedBy, 'Home');
    await expectLater(
      repo.restoreTrashEntry(TrashKind.task, 'solo'),
      throwsA(isA<RepositoryException>()),
    );
    await repo.restoreTrashEntry(TrashKind.project, 'p1');
    expect(await liveIds(), {'root', 'kid', 'arch', 'w1'});
    expect((await repo.loadTrash()).map((e) => e.id), ['solo']);
    await repo.restoreTrashEntry(TrashKind.task, 'solo');
    expect(await liveIds(), contains('solo'));
  });

  test(
    'a synchronized trash is ONE operation listing the live subtree',
    () async {
      await repo.trashTaskTree('root');
      final trash = ops('trash');
      expect(trash, hasLength(1));
      expect(trash.single['entity_id'], 'root');
      final payload = jsonDecode(trash.single['payload_json'] as String) as Map;
      expect(payload['batch_id'], isA<String>());
      expect(payload['tree'], ['kid']);
      expect(ops('delete'), isEmpty);
    },
  );

  test(
    'claiming builds the manifest with the batch id and base versions',
    () async {
      // Acknowledge the creates so the base versions are known, then trash.
      final store = OutboxStore(
        db,
        ids: SequentialIdGenerator([for (var i = 0; i < 500; i++) 'o-$i']),
      );
      var seq = 0;
      for (;;) {
        final batch = store.claimBatch();
        if (batch.isEmpty) break;
        store.acknowledge(
          [for (final c in batch) c.operationId],
          [
            for (final c in batch)
              {
                'operation_id': c.operationId,
                'status': 'applied',
                'applied_version': 1,
                'version_before': 0,
                'row': {'id': c.entityId, 'version': 1},
              },
          ],
        );
        seq++;
      }
      expect(seq, greaterThan(0));
      await repo.trashTaskTree('root');
      final batch = store.claimBatch();
      final op = batch.single;
      expect(op.opType, 'trash');
      expect(op.wire['base_version'], 1);
      final patch = op.wire['patch'] as Map;
      expect(patch['batch_id'], isA<String>());
      expect(patch['tree'], [
        {'id': 'kid', 'base_version': 1},
      ]);
    },
  );

  test('restore queues one restore operation for the batch', () async {
    await repo.trashTaskTree('root');
    final batch = (jsonDecode(
      ops('trash').single['payload_json'] as String,
    ) as Map)['batch_id'];
    await repo.restoreTrashEntry(TrashKind.task, 'root');
    final restore = ops('restore');
    expect(restore, hasLength(1));
    expect(jsonDecode(restore.single['payload_json'] as String), {
      'batch_id': batch,
    });
  });

  test('purging is the existing permanent delete, and only trashed entries qualify in the UI', () async {
    await repo.trashTaskTree('root');
    await repo.softDeleteTaskTree('root');
    expect(await repo.loadTrash(), isEmpty);
    expect(
      db.raw
          .select(
            "SELECT id FROM tasks WHERE deleted_at IS NOT NULL ORDER BY id",
          )
          .map((r) => r['id']),
      ['kid', 'root'],
    );
    expect(ops('delete'), hasLength(1));
    // A purged entry cannot come back.
    await expectLater(
      repo.restoreTrashEntry(TrashKind.task, 'root'),
      throwsA(isA<RepositoryException>()),
    );
  });

  test(
    'a server without the Trash refuses to trash a synchronized item',
    () async {
      supported = false;
      expect(repo.trashAvailable, isFalse);
      await expectLater(
        repo.trashTaskTree('root'),
        throwsA(isA<RepositoryException>()),
      );
      expect(await liveIds(), contains('root'));
      expect(ops('trash'), isEmpty);
    },
  );

  test('moving something already in the Trash is refused', () async {
    await repo.trashTaskTree('root');
    await expectLater(
      repo.trashTaskTree('root'),
      throwsA(isA<RepositoryException>()),
    );
    await expectLater(
      repo.trashTaskTree('kid'),
      throwsA(isA<RepositoryException>()),
    );
  });

  test('a file survives a restart with the Trash intact', () async {
    await repo.trashTaskTree('root');
    final path = db.filePath;
    db.close();
    db = LocalDatabase.open(path);
    repo = SqliteTaskRepository(db, ownerId: 'owner');
    expect((await repo.loadTrash()).single.id, 'root');
    expect(await liveIds(), isNot(contains('root')));
  });
}

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexora/app/nexora_app.dart';
import 'package:nexora/features/tasks/presentation/strings/app_strings.dart';
import 'package:nexora/features/tasks/presentation/tasks_notifier.dart';

import '../support/task_fixtures.dart';
import '../support/workspace_harness.dart';

/// The Trash screen (ADR 0005): reached from the top right of the Projects
/// overview; moving things there is restorable; deleting for good is only here
/// and asks separately.
Future<(TasksNotifier, Harness)> _pump(WidgetTester tester) async {
  final harness = await loadedHarness(
    tasks: [
      makeTask(id: 'parent', title: 'Parent'),
      makeTask(id: 'child', parentId: 'parent', title: 'Child'),
      makeTask(id: 'solo', title: 'Solo'),
    ],
    projects: testProjects,
  );
  final notifier = TasksNotifier(harness.workspace);
  tester.view.physicalSize = const Size(1400, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(NexoraApp(notifier: notifier));
  await tester.pumpAndSettle();
  return (notifier, harness);
}

Future<void> _openTrash(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('nav-projects')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('open-trash')));
  await tester.pumpAndSettle();
}

Future<void> _trashParent(WidgetTester tester, TasksNotifier n) async {
  n.selectTask('parent');
  await tester.pumpAndSettle();
  await tester.ensureVisible(find.byKey(const ValueKey('delete-task')));
  await tester.tap(find.byKey(const ValueKey('delete-task')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('delete-confirm')));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('the Trash opens from the Projects overview and starts empty', (
    tester,
  ) async {
    await _pump(tester);
    await _openTrash(tester);
    expect(find.byKey(const ValueKey('trash-pane')), findsOneWidget);
    expect(find.byKey(const ValueKey('trash-empty')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('trash-back')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('projects-pane')), findsOneWidget);
  });

  testWidgets(
    'moving a task to the Trash keeps it restorable with its subtask',
    (tester) async {
      final (n, _) = await _pump(tester);
      await _trashParent(tester, n);
      expect(n.state.tasks.keys, ['solo']);
      expect(find.text(AppStrings.taskDeleted), findsOneWidget);
      await _openTrash(tester);
      expect(find.byKey(const ValueKey('trash-entry-parent')), findsOneWidget);
      // The subtask is part of the entry, not an entry of its own.
      expect(find.byKey(const ValueKey('trash-entry-child')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('trash-restore-parent')));
      await tester.pumpAndSettle();
      expect(n.state.tasks.keys.toSet(), {'parent', 'child', 'solo'});
      expect(n.state.tasks['child']!.parentId, 'parent');
      expect(find.byKey(const ValueKey('trash-entry-parent')), findsNothing);
    },
  );

  testWidgets('deleting for good asks separately; Cancel keeps the entry', (
    tester,
  ) async {
    final (n, _) = await _pump(tester);
    await _trashParent(tester, n);
    await _openTrash(tester);
    await tester.tap(find.byKey(const ValueKey('trash-purge-parent')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('delete-dialog')), findsOneWidget);
    expect(find.text(AppStrings.trashPurgeBody(2, false)), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('delete-cancel')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('trash-entry-parent')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('trash-purge-parent')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('delete-confirm')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('trash-entry-parent')), findsNothing);
    expect(await n.loadTrash(), isEmpty);
    expect(n.state.tasks.containsKey('parent'), isFalse);
  });

  testWidgets('a project goes to the Projects tab, not the Tasks tab', (
    tester,
  ) async {
    final (n, _) = await _pump(tester);
    await n.trashProject('p2');
    await tester.pumpAndSettle();
    await _openTrash(tester);
    expect(find.byKey(const ValueKey('trash-entry-p2')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('trash-tab-projects')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('trash-entry-p2')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('trash-restore-p2')));
    await tester.pumpAndSettle();
    expect(n.state.projects.map((p) => p.id), ['p1', 'p2']);
  });

  testWidgets('without server support nothing is moved and the user is told', (
    tester,
  ) async {
    final (n, h) = await _pump(tester);
    h.repository.trashIsAvailable = false;
    n.selectTask('parent');
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('delete-task')));
    await tester.tap(find.byKey(const ValueKey('delete-task')));
    await tester.pumpAndSettle();
    expect(find.text(AppStrings.errorTrashUnavailable), findsOneWidget);
    expect(find.byKey(const ValueKey('delete-dialog')), findsNothing);
    expect(n.state.tasks.containsKey('parent'), isTrue);
  });
}

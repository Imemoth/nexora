import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexora/app/nexora_app.dart';
import 'package:nexora/features/tasks/application/nav_selection.dart';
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
  await tester.tap(find.byKey(const ValueKey('trash-open-projects')));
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
    expect(find.text(AppStrings.trashBackTo('Projects')), findsOneWidget);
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
      await tester.tap(find.byKey(const ValueKey('trash-tab-tasks')));
      await tester.pumpAndSettle();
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
    await tester.tap(find.byKey(const ValueKey('trash-tab-tasks')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('trash-purge-parent')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('delete-dialog')), findsOneWidget);
    expect(
      find.text(AppStrings.trashPurgeBody(2, false, synced: false)),
      findsOneWidget,
    );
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
    // The Projects overview opens the Projects tab directly.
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

  group('entry points', () {
    Finder tab(String t) => find.byKey(ValueKey('trash-tab-$t'));

    bool selected(WidgetTester tester, String t) {
      final w = tester.widget(tab(t));
      return (w as dynamic).selected as bool;
    }

    Future<TasksNotifier> withTrashed(WidgetTester tester) async {
      final (n, h) = await _pump(tester);
      // Local-only mode: no sync panel, so the purge wording has no devices.
      await n.trashProject('p2');
      await tester.pumpAndSettle();
      return n;
    }

    testWidgets('Projects overview: Projects Trash opens the Projects tab', (
      tester,
    ) async {
      await withTrashed(tester);
      await _openTrash(tester);
      expect(selected(tester, 'projects'), isTrue);
      expect(find.byKey(const ValueKey('trash-entry-p2')), findsOneWidget);
    });

    testWidgets(
      'Projects overview: New project and Trash sit in the side panel',
      (tester) async {
        await _pump(tester);
        await tester.tap(find.byKey(const ValueKey('nav-projects')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('projects-side-pane')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('new-project')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('trash-open-projects')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('projects-inline-actions')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'a project list: Tasks Trash is filtered, All projects widens it, '
      'Back keeps the project',
      (tester) async {
        final (n, _) = await _pump(tester);
        n.selectProject('p1');
        await tester.pumpAndSettle();
        await n.trashTask('solo');
        await tester.pumpAndSettle();
        // A task of the other project in the Trash too.
        n.selectProject('p2');
        await tester.pumpAndSettle();
        n.selectProject('p1');
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('trash-open-tasks')));
        await tester.pumpAndSettle();
        expect(selected(tester, 'tasks'), isTrue);
        expect(find.byKey(const ValueKey('trash-scope-all')), findsOneWidget);
        expect(find.byKey(const ValueKey('trash-entry-solo')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('trash-scope-all')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('trash-entry-solo')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('trash-back')));
        await tester.pumpAndSettle();
        expect((n.state.selection as ProjectSelection).projectId, 'p1');
        expect(find.byKey(const ValueKey('task-list-pane')), findsOneWidget);
        expect(find.byKey(const ValueKey('trash-pane')), findsNothing);
      },
    );

    testWidgets(
      'Dashboard: a small Trash button opens all projects, Tasks tab',
      (tester) async {
        final (n, _) = await _pump(tester);
        n.selectDashboard();
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('dashboard-trash')));
        await tester.pumpAndSettle();
        expect(selected(tester, 'tasks'), isTrue);
        expect(find.byKey(const ValueKey('trash-scope-all')), findsNothing);
        expect(find.text(AppStrings.trashBackTo('Dashboard')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('trash-back')));
        await tester.pumpAndSettle();
        expect(n.state.selection, isA<DashboardSelection>());
      },
    );

    testWidgets('leaving the origin view closes the Trash', (tester) async {
      final (n, _) = await _pump(tester);
      await tester.tap(find.byKey(const ValueKey('trash-open-tasks')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('trash-pane')), findsOneWidget);
      n.selectDashboard();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('trash-pane')), findsNothing);
      expect(find.byKey(const ValueKey('dashboard-trash')), findsOneWidget);
    });

    testWidgets('narrow window: the same actions stay reachable inline', (
      tester,
    ) async {
      final (n, _) = await _pump(tester);
      tester.view.physicalSize = const Size(800, 900);
      await tester.pumpAndSettle();
      // Task list: a Trash button in the header instead of the side panel.
      expect(find.byKey(const ValueKey('trash-open-tasks')), findsOneWidget);
      expect(find.byKey(const ValueKey('new-task')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('nav-projects')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('projects-inline-actions')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('trash-open-projects')));
      await tester.pumpAndSettle();
      expect(selected(tester, 'projects'), isTrue);
      expect(n.state.selection, isA<ProjectsSelection>());
      expect(tester.takeException(), isNull);
    });

    testWidgets('selecting a task replaces the side actions with the editor', (
      tester,
    ) async {
      final (n, _) = await _pump(tester);
      final heading = find.text(AppStrings.sideActionsHeading.toUpperCase());
      expect(heading, findsOneWidget);
      n.selectTask('solo');
      await tester.pumpAndSettle();
      expect(heading, findsNothing);
      expect(find.byKey(const ValueKey('delete-task')), findsOneWidget);
    });

    testWidgets('purge wording: local-only names no other devices', (
      tester,
    ) async {
      final (n, _) = await _pump(tester);
      await _trashParent(tester, n);
      await tester.tap(find.byKey(const ValueKey('trash-open-tasks')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('trash-purge-parent')));
      await tester.pumpAndSettle();
      expect(find.textContaining('all your devices'), findsNothing);
      expect(find.byKey(const ValueKey('delete-confirm')), findsOneWidget);
    });
  });

  test('purge wording names devices only when synced', () {
    expect(
      AppStrings.trashPurgeBody(2, false, synced: true),
      contains('all your devices'),
    );
    for (final isProject in [false, true]) {
      expect(
        AppStrings.trashPurgeBody(3, isProject, synced: false),
        isNot(contains('devices')),
      );
    }
  });
}

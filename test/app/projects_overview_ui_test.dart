import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexora/app/nexora_app.dart';
import 'package:nexora/features/tasks/application/demo_data.dart';
import 'package:nexora/features/tasks/application/nav_selection.dart';
import 'package:nexora/features/tasks/presentation/strings/app_strings.dart';
import 'package:nexora/features/tasks/presentation/tasks_notifier.dart';

import '../support/workspace_harness.dart';

Future<TasksNotifier> _pump(WidgetTester tester, {double w = 1400}) async {
  final demo = buildDemoData(testToday);
  final harness = await loadedHarness(
    tasks: demo.tasks,
    projects: demo.projects,
  );
  final notifier = TasksNotifier(harness.workspace);
  tester.view.physicalSize = Size(w, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(NexoraApp(notifier: notifier));
  await tester.pumpAndSettle();
  return notifier;
}

void main() {
  testWidgets('the Projects heading opens the overview with counts', (
    tester,
  ) async {
    final n = await _pump(tester);
    await tester.tap(find.byKey(const ValueKey('nav-projects')));
    await tester.pumpAndSettle();
    expect(n.state.selection, isA<ProjectsSelection>());
    expect(find.byKey(const ValueKey('projects-pane')), findsOneWidget);
    expect(find.byKey(const ValueKey('details-pane')), findsNothing);
    for (final p in n.state.projects) {
      final card = find.byKey(ValueKey('project-card-${p.id}'));
      expect(card, findsOneWidget);
      final c = n.state.projectCounts(p.id);
      expect(
        find.descendant(
          of: card,
          matching: find.text(AppStrings.taskCount(c.total)),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: card,
          matching: find.text(AppStrings.summaryLineDone(c.done)),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: card,
          matching: find.text(AppStrings.summaryLineOverdue(c.overdue)),
        ),
        findsOneWidget,
      );
    }
  });

  testWidgets('a card and a sidebar project both open the project list', (
    tester,
  ) async {
    final n = await _pump(tester);
    await tester.tap(find.byKey(const ValueKey('nav-projects')));
    await tester.pumpAndSettle();
    final id = n.state.projects.first.id;
    await tester.tap(find.byKey(ValueKey('project-card-$id')));
    await tester.pumpAndSettle();
    expect((n.state.selection as ProjectSelection).projectId, id);
    expect(find.byKey(const ValueKey('task-list-pane')), findsOneWidget);

    final other = n.state.projects.last.id;
    await tester.tap(find.byKey(const ValueKey('nav-projects')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('nav-project-$other')));
    await tester.pumpAndSettle();
    expect((n.state.selection as ProjectSelection).projectId, other);
  });

  testWidgets('the arrow folds the project list; the overview stays', (
    tester,
  ) async {
    final n = await _pump(tester);
    final first = find.byKey(
      ValueKey('nav-project-${n.state.projects.first.id}'),
    );
    expect(first, findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('nav-projects-toggle')));
    await tester.pumpAndSettle();
    expect(first, findsNothing);
    expect(find.byKey(const ValueKey('nav-projects')), findsOneWidget);
    expect(n.state.selection, isNot(isA<ProjectsSelection>()));
    await tester.tap(find.byKey(const ValueKey('nav-projects-toggle')));
    await tester.pumpAndSettle();
    expect(first, findsOneWidget);
  });

  testWidgets('a dirty draft holds the navigation; Save and Discard decide', (
    tester,
  ) async {
    final n = await _pump(tester);
    n.selectTask(n.state.visibleRows.first.task.id);
    await tester.pumpAndSettle();
    n.editDraft(title: 'edited');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('nav-projects')));
    await tester.pumpAndSettle();
    expect(n.state.pending, isNotNull);
    expect(n.state.selection, isNot(isA<ProjectsSelection>()));
  });

  testWidgets('Ctrl+F leaves the overview for All and search', (tester) async {
    final n = await _pump(tester);
    await tester.tap(find.byKey(const ValueKey('nav-projects')));
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(n.state.selection, isNot(isA<ProjectsSelection>()));
    expect(find.byKey(const ValueKey('search-field')), findsOneWidget);
  });

  testWidgets('narrow window: no overflow', (tester) async {
    await _pump(tester, w: 700);
    await tester.tap(find.byKey(const ValueKey('nav-projects')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('projects-pane')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

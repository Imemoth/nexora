import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexora/app/nexora_app.dart';
import 'package:nexora/features/tasks/application/demo_data.dart';
import 'package:nexora/features/tasks/presentation/strings/app_strings.dart';
import 'package:nexora/features/tasks/presentation/tasks_notifier.dart';

import '../support/workspace_harness.dart';

Future<TasksNotifier> _pump(WidgetTester tester) async {
  final demo = buildDemoData(testToday);
  final harness = await loadedHarness(
    tasks: demo.tasks,
    projects: demo.projects,
  );
  final notifier = TasksNotifier(harness.workspace);
  tester.view.physicalSize = const Size(1400, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(NexoraApp(notifier: notifier));
  await tester.pumpAndSettle();
  return notifier;
}

void main() {
  testWidgets('archived tasks are hidden until the Archived chip is chosen', (
    tester,
  ) async {
    await _pump(tester);
    expect(find.byKey(const ValueKey('row-work-archive')), findsNothing);
    expect(find.byKey(const ValueKey('filter-archived')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('filter-archived')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('row-work-archive')), findsOneWidget);
    // Only the archived task is listed; Done is a different status.
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('list-count'))).data,
      AppStrings.taskCount(1),
    );
    // The summary counts the same set: the archived task is not done.
    expect(find.text(AppStrings.summaryLineDone(0)), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('filter-all')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('row-work-archive')), findsNothing);
  });

  testWidgets('a selected archived task offers Show archived', (tester) async {
    final notifier = await _pump(tester);
    notifier.selectTask('work-archive');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('reveal-show-archived')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('reveal-show-archived')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('row-work-archive')), findsOneWidget);
    expect(find.byKey(const ValueKey('reveal-show-archived')), findsNothing);
  });

  testWidgets('a status chip labels the count as a part of the whole view', (
    tester,
  ) async {
    final n = await _pump(tester);
    final total = n.state.resultCount;
    await tester.tap(find.byKey(const ValueKey('filter-done')));
    await tester.pumpAndSettle();
    final shown = n.state.shownTasks.length;
    expect(shown, lessThan(total));
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('list-count'))).data,
      AppStrings.taskCountOf(shown, total),
    );
    // Done and overdue come from the same shown set, never the whole view.
    expect(find.text(AppStrings.summaryLineDone(shown)), findsOneWidget);
    expect(find.text(AppStrings.summaryLineOverdue(0)), findsOneWidget);
  });
}

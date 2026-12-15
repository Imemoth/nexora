import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexora/app/nexora_app.dart';
import 'package:nexora/features/tasks/application/demo_data.dart';
import 'package:nexora/features/tasks/domain/task_priority.dart';
import 'package:nexora/features/tasks/presentation/status_badge.dart';
import 'package:nexora/features/tasks/presentation/tasks_notifier.dart';

import '../support/workspace_harness.dart';

Future<TasksNotifier> _pump(WidgetTester tester, double width) async {
  final demo = buildDemoData(testToday);
  final harness = await loadedHarness(
    tasks: demo.tasks,
    projects: demo.projects,
  );
  final notifier = TasksNotifier(harness.workspace);
  tester.view.physicalSize = Size(width, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(NexoraApp(notifier: notifier));
  await tester.pumpAndSettle();
  return notifier;
}

void main() {
  testWidgets('wide: priority and due date line up, status stays right', (
    tester,
  ) async {
    final n = await _pump(tester, 1600);
    final tasks = n.state.visibleRows.map((r) => r.task).toList();
    final withDue = [
      for (final t in tasks)
        if (t.dueDate != null) t.id,
    ];
    final withPriority = [
      for (final t in tasks)
        if (t.priority != TaskPriority.none) t.id,
    ];
    expect(withDue.length, greaterThan(1));
    expect(withPriority.length, greaterThan(1));
    final dueX = {
      for (final id in withDue)
        tester.getTopLeft(find.byKey(ValueKey('due-$id'))).dx,
    };
    final prioX = {
      for (final id in withPriority)
        tester.getTopLeft(find.byKey(ValueKey('priority-$id'))).dx,
    };
    expect(dueX.length, 1, reason: 'one due column');
    expect(prioX.length, 1, reason: 'one priority column');
    expect(prioX.single, lessThan(dueX.single));
    final badgeRight = {
      for (final b in find.byType(StatusBadge).evaluate())
        tester.getTopRight(find.byWidget(b.widget)).dx,
    };
    expect(badgeRight.length, 1, reason: 'status badges share the right edge');
    expect(dueX.single, lessThan(badgeRight.single));
  });

  testWidgets('narrow: title and due date stay readable, no overflow', (
    tester,
  ) async {
    final n = await _pump(tester, 900);
    final withDue = [
      for (final r in n.state.visibleRows)
        if (r.task.dueDate != null) r.task.id,
    ];
    for (final id in withDue) {
      expect(find.byKey(ValueKey('due-$id')), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
  });
}

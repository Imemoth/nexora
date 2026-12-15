import 'package:flutter_test/flutter_test.dart';
import 'package:nexora/features/tasks/application/nav_selection.dart';
import 'package:nexora/features/tasks/application/workspace_state.dart';
import 'package:nexora/features/tasks/domain/smart_view.dart';
import 'package:nexora/features/tasks/domain/task_status.dart';

import '../../../support/workspace_harness.dart';

void main() {
  Future<dynamic> harness() async {
    final tasks = sampleTasks();
    return loadedHarness(
      tasks: [
        for (final t in tasks)
          if (t.id == tasks.first.id)
            t.copyWith(status: TaskStatus.archived)
          else
            t,
      ],
    );
  }

  test('the default list hides archived tasks; Done stays visible', () async {
    final h = await harness();
    final ws = h.workspace;
    ws.requestSelectView(SmartView.all);
    final ids = ws.state.visibleRows.map((r) => r.task.id).toSet();
    expect(
      ws.state.visibleRows.any((r) => r.task.status == TaskStatus.archived),
      isFalse,
    );
    expect(ids, isNotEmpty);
    expect(ws.state.statusCount(null), ids.length);
  });

  test(
    'the Archived filter shows only archived tasks and counts them',
    () async {
      final h = await harness();
      final ws = h.workspace;
      ws.requestSelectView(SmartView.all);
      ws.requestStatusFilter(TaskStatus.archived);
      expect(ws.state.visibleRows, isNotEmpty);
      expect(
        ws.state.visibleRows.every((r) => r.task.status == TaskStatus.archived),
        isTrue,
      );
      expect(ws.state.statusCount(TaskStatus.archived), 1);
      expect(ws.state.resultCount, 1);
    },
  );

  test('Done is independent of Archived', () async {
    final h = await harness();
    final ws = h.workspace;
    ws.requestSelectView(SmartView.all);
    ws.requestStatusFilter(TaskStatus.done);
    expect(
      ws.state.visibleRows.every((r) => r.task.status == TaskStatus.done),
      isTrue,
    );
  });

  test('an archived selected task is hidden with its own reason', () async {
    final h = await harness();
    final ws = h.workspace;
    ws.requestSelectView(SmartView.all);
    final archived = ws.state.tasks.values.firstWhere(
      (t) => t.status == TaskStatus.archived,
    );
    ws.requestSelectTask(archived.id);
    expect(ws.state.hiddenReasons, {HiddenReason.archivedHidden});
    ws.requestStatusFilter(TaskStatus.archived);
    expect(ws.state.selectedTaskHidden, isFalse);
  });

  test('sidebar counts leave archived tasks out', () async {
    final h = await harness();
    final s = h.workspace.state;
    final allActive = s.tasks.values
        .where((t) => t.status != TaskStatus.archived)
        .length;
    expect(s.countFor(const SmartViewSelection(SmartView.all)), allActive);
  });
}

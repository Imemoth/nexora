import 'package:flutter_test/flutter_test.dart';
import 'package:nexora/features/tasks/application/demo_data.dart';
import 'package:nexora/features/tasks/application/nav_selection.dart';
import 'package:nexora/features/tasks/application/workspace_transition.dart';
import 'package:nexora/features/tasks/domain/task_status.dart';

import '../../../support/workspace_harness.dart';

void main() {
  test(
    'Projects is navigation only: no rows, no draft, no new entity',
    () async {
      final demo = buildDemoData(testToday);
      final h = await loadedHarness(tasks: demo.tasks, projects: demo.projects);
      final ws = h.workspace;
      final projectCount = ws.state.projects.length;
      ws.requestSelectProjects();
      expect(ws.state.selection, isA<ProjectsSelection>());
      expect(ws.state.visibleRows, isEmpty);
      expect(ws.state.projects.length, projectCount);
    },
  );

  test('counts are total, done and overdue without archived tasks', () async {
    final demo = buildDemoData(testToday);
    final h = await loadedHarness(tasks: demo.tasks, projects: demo.projects);
    final s = h.workspace.state;
    for (final p in s.projects) {
      final own = s.tasks.values.where(
        (t) => t.projectId == p.id && t.status != TaskStatus.archived,
      );
      final c = s.projectCounts(p.id);
      expect(c.total, own.length, reason: p.name);
      expect(c.done, own.where((t) => t.status == TaskStatus.done).length);
      expect(
        c.overdue,
        own
            .where(
              (t) =>
                  t.status != TaskStatus.done &&
                  t.dueDate != null &&
                  t.dueDate!.compareTo(s.today) < 0,
            )
            .length,
      );
    }
  });

  test('a dirty draft holds the Projects navigation at the gate', () async {
    final h = await loadedHarness(tasks: sampleTasks());
    final ws = h.workspace;
    ws.requestSelectTask('a');
    ws.editDraft(title: 'changed');
    ws.requestSelectProjects();
    expect(ws.state.pending?.transition, isA<TransitionSelectProjects>());
    expect(ws.state.selection, isNot(isA<ProjectsSelection>()));
    await ws.resolvePending(PendingResolution.discard);
    expect(ws.state.selection, isA<ProjectsSelection>());
  });

  test('a project still opens its own list from the overview', () async {
    final demo = buildDemoData(testToday);
    final h = await loadedHarness(tasks: demo.tasks, projects: demo.projects);
    final ws = h.workspace;
    ws.requestSelectProjects();
    final id = ws.state.projects.first.id;
    ws.requestSelectProject(id);
    expect((ws.state.selection as ProjectSelection).projectId, id);
    expect(ws.state.visibleRows, isNotEmpty);
  });
}

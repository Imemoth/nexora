import 'package:flutter/material.dart';
import 'package:nexora/app/theme.dart';
import 'package:nexora/features/tasks/application/workspace_state.dart';
import 'package:nexora/features/tasks/presentation/focus_ring.dart';
import 'package:nexora/features/tasks/presentation/strings/app_strings.dart';
import 'package:nexora/features/tasks/presentation/tasks_scope.dart';
import 'package:nexora/features/tasks/presentation/theme/nexora_colors.dart';

import 'project_tile.dart';
import 'trash_pane.dart';

/// The Projects overview: every existing project with its task counts. A
/// navigation parent only. Choosing a project opens its own task list, the same
/// as the sidebar entry. It reads existing state and writes nothing.
class ProjectsPane extends StatefulWidget {
  const ProjectsPane({super.key});

  @override
  State<ProjectsPane> createState() => _ProjectsPaneState();
}

class _ProjectsPaneState extends State<ProjectsPane> {
  bool _showTrash = false;

  @override
  Widget build(BuildContext context) {
    if (_showTrash) {
      return TrashPane(onBack: () => setState(() => _showTrash = false));
    }
    final notifier = TasksScope.of(context);
    final state = notifier.state;
    final c = NexoraColors.of(context);
    return ListView(
      key: const ValueKey('projects-pane'),
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                AppStrings.projectsHeader,
                key: const ValueKey('projects-title'),
                style: NexoraText.titlePage.copyWith(color: c.text1),
              ),
            ),
            TextButton.icon(
              key: const ValueKey('open-trash'),
              onPressed: () => setState(() => _showTrash = true),
              icon: const Icon(Icons.delete_outline, size: 18),
              label: const Text(AppStrings.trashOpen),
            ),
          ],
        ),
        const SizedBox(height: 2),
        Text(
          AppStrings.projectCount(state.projects.length),
          style: NexoraText.caption.copyWith(color: c.textMuted),
        ),
        const SizedBox(height: 16),
        if (state.projects.isEmpty)
          Text(
            AppStrings.projectsOverviewEmpty,
            key: const ValueKey('projects-empty'),
            style: NexoraText.body.copyWith(color: c.text2),
          ),
        for (var i = 0; i < state.projects.length; i++)
          _ProjectCard(
            key: ValueKey('project-card-${state.projects[i].id}'),
            name: state.projects[i].name,
            dot: projectDotColor(c, i),
            counts: state.projectCounts(state.projects[i].id),
            onTap: () => notifier.selectProject(state.projects[i].id),
          ),
      ],
    );
  }
}

class _ProjectCard extends StatelessWidget {
  const _ProjectCard({
    super.key,
    required this.name,
    required this.dot,
    required this.counts,
    required this.onTap,
  });

  final String name;
  final Color dot;
  final ProjectCounts counts;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = NexoraColors.of(context);
    final label = NexoraText.label.copyWith(color: c.text2);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Semantics(
        button: true,
        label: AppStrings.openProjectLabel(
          name,
          counts.total,
          counts.done,
          counts.overdue,
        ),
        excludeSemantics: true,
        child: Material(
          color: c.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: c.border),
          ),
          child: FocusRing(
            radius: 10,
            child: InkWell(
              borderRadius: BorderRadius.circular(14),
              hoverColor: c.surface2,
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 14,
                ),
                child: Row(
                  children: [
                    Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        color: dot,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Wrap(
                        spacing: 16,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 360),
                            child: Text(
                              name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: NexoraText.bodyStrong.copyWith(
                                color: c.text1,
                              ),
                            ),
                          ),
                          Text(
                            AppStrings.taskCount(counts.total),
                            key: const ValueKey('count-total'),
                            style: label,
                          ),
                          Text(
                            AppStrings.summaryLineDone(counts.done),
                            key: const ValueKey('count-done'),
                            style: label,
                          ),
                          Text(
                            AppStrings.summaryLineOverdue(counts.overdue),
                            key: const ValueKey('count-overdue'),
                            style: label.copyWith(
                              color: counts.overdue > 0
                                  ? c.statusOverdue
                                  : c.text2,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Icon(Icons.chevron_right, size: 18, color: c.textMuted),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

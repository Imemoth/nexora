import 'package:flutter/material.dart';
import 'package:nexora/app/theme.dart';
import 'package:nexora/features/tasks/application/workspace_state.dart';
import 'package:nexora/features/tasks/presentation/focus_ring.dart';
import 'package:nexora/features/tasks/presentation/strings/app_strings.dart';
import 'package:nexora/features/tasks/presentation/tasks_scope.dart';
import 'package:nexora/features/tasks/presentation/theme/nexora_colors.dart';

import 'app_chrome.dart';
import 'project_tile.dart';
import 'side_panels.dart';

/// The Projects overview: every existing project in a compact table with its
/// active, done and overdue task counts. A navigation parent only. Choosing a
/// project opens its own task list, the same as the sidebar entry. It reads
/// existing state and writes nothing. New project and the Trash live in the
/// side panel; in a window too narrow for it they sit above the table.
class ProjectsPane extends StatelessWidget {
  const ProjectsPane({super.key});

  static const double _numberWidth = 76;

  @override
  Widget build(BuildContext context) {
    final notifier = TasksScope.of(context);
    final state = notifier.state;
    final c = NexoraColors.of(context);
    final sidePanel = AppChrome.maybeOf(context)?.sideActionsShown ?? false;
    final head = NexoraText.overline.copyWith(color: c.textMuted);
    return ListView(
      key: const ValueKey('projects-pane'),
      children: [
        Text(
          AppStrings.projectsHeader,
          key: const ValueKey('projects-title'),
          style: NexoraText.titlePage.copyWith(color: c.text1),
        ),
        const SizedBox(height: 2),
        Text(
          AppStrings.projectCount(state.projects.length),
          style: NexoraText.caption.copyWith(color: c.textMuted),
        ),
        if (!sidePanel) ...[
          const SizedBox(height: 12),
          const Wrap(
            key: ValueKey('projects-inline-actions'),
            spacing: 8,
            runSpacing: 8,
            children: [
              NewProjectButton(key: ValueKey('new-project')),
              ProjectsTrashButton(key: ValueKey('trash-open-projects')),
            ],
          ),
          const OverdueProjects(),
        ],
        const SizedBox(height: 16),
        if (state.projects.isEmpty)
          Text(
            AppStrings.projectsOverviewEmpty,
            key: const ValueKey('projects-empty'),
            style: NexoraText.body.copyWith(color: c.text2),
          )
        else
          DecoratedBox(
            decoration: BoxDecoration(
              color: c.surface,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: c.border),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(13),
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
                    child: Row(
                      children: [
                        const SizedBox(width: 22),
                        Expanded(
                          child: Text(
                            AppStrings.projectsColProject.toUpperCase(),
                            style: head,
                          ),
                        ),
                        _Number(
                          AppStrings.projectsColActive.toUpperCase(),
                          style: head,
                        ),
                        _Number(
                          AppStrings.projectsColDone.toUpperCase(),
                          style: head,
                        ),
                        _Number(
                          AppStrings.projectsColOverdue.toUpperCase(),
                          style: head,
                        ),
                        const SizedBox(width: 22),
                      ],
                    ),
                  ),
                  for (var i = 0; i < state.projects.length; i++)
                    _ProjectRow(
                      key: ValueKey('project-card-${state.projects[i].id}'),
                      name: state.projects[i].name,
                      dot: projectDotColor(c, i),
                      counts: state.projectCounts(state.projects[i].id),
                      onTap: () => notifier.selectProject(state.projects[i].id),
                    ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

/// A right-aligned fixed-width number cell, so the columns line up.
class _Number extends StatelessWidget {
  const _Number(this.text, {required this.style, super.key});

  final String text;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: ProjectsPane._numberWidth,
      child: Text(text, textAlign: TextAlign.right, style: style),
    );
  }
}

class _ProjectRow extends StatelessWidget {
  const _ProjectRow({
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
    final cell = NexoraText.body.copyWith(color: c.text2);
    final active = counts.total - counts.done;
    return Semantics(
      button: true,
      label: AppStrings.openProjectLabel(
        name,
        counts.total,
        counts.done,
        counts.overdue,
      ),
      excludeSemantics: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: c.border)),
        ),
        child: FocusRing(
          radius: 8,
          child: InkWell(
            hoverColor: c.surface2,
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  children: [
                    Container(
                      width: 10,
                      height: 10,
                      margin: const EdgeInsets.only(right: 12),
                      decoration: BoxDecoration(
                        color: dot,
                        shape: BoxShape.circle,
                      ),
                    ),
                    Expanded(
                      child: Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: NexoraText.bodyStrong.copyWith(color: c.text1),
                      ),
                    ),
                    _Number(
                      '$active',
                      key: const ValueKey('count-active'),
                      style: cell,
                    ),
                    _Number(
                      '${counts.done}',
                      key: const ValueKey('count-done'),
                      style: cell,
                    ),
                    _Number(
                      '${counts.overdue}',
                      key: const ValueKey('count-overdue'),
                      style: cell.copyWith(
                        color: counts.overdue > 0 ? c.statusOverdue : c.text2,
                        fontWeight: counts.overdue > 0 ? FontWeight.w700 : null,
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

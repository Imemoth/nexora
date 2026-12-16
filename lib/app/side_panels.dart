import 'package:flutter/material.dart';
import 'package:nexora/app/theme.dart';
import 'package:nexora/features/tasks/application/nav_selection.dart';
import 'package:nexora/features/tasks/domain/trash_entry.dart';
import 'package:nexora/features/tasks/presentation/keyboard_actions.dart';
import 'package:nexora/features/tasks/presentation/keycap.dart';
import 'package:nexora/features/tasks/presentation/keymap.dart';
import 'package:nexora/features/tasks/presentation/strings/app_strings.dart';
import 'package:nexora/features/tasks/presentation/tasks_scope.dart';
import 'package:nexora/features/tasks/presentation/theme/nexora_colors.dart';

import 'account_actions.dart';
import 'app_chrome.dart';

/// The right-hand panel of the Tasks list while no task is selected: the
/// create and Trash actions. Selecting a task brings the editor back.
class TasksSidePanel extends StatelessWidget {
  const TasksSidePanel({super.key});

  @override
  Widget build(BuildContext context) {
    final c = NexoraColors.of(context);
    return KeymapScope(
      inEditor: true,
      child: ColoredBox(
        color: c.panel,
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                AppStrings.sideActionsHeading.toUpperCase(),
                style: NexoraText.overline.copyWith(color: c.textMuted),
              ),
              const SizedBox(height: 12),
              const NewTaskButton(key: ValueKey('new-task')),
              const SizedBox(height: 8),
              const TasksTrashButton(key: ValueKey('trash-open-tasks')),
            ],
          ),
        ),
      ),
    );
  }
}

/// The right-hand panel of the Projects overview: New project, the Projects
/// Trash and, when some project has overdue tasks, a short list of them.
class ProjectsSidePanel extends StatelessWidget {
  const ProjectsSidePanel({super.key});

  @override
  Widget build(BuildContext context) {
    final c = NexoraColors.of(context);
    return KeymapScope(
      inEditor: true,
      child: ColoredBox(
        color: c.panel,
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Text(
              AppStrings.sideActionsHeading.toUpperCase(),
              style: NexoraText.overline.copyWith(color: c.textMuted),
            ),
            const SizedBox(height: 12),
            const NewProjectButton(key: ValueKey('new-project')),
            const SizedBox(height: 8),
            const ProjectsTrashButton(key: ValueKey('trash-open-projects')),
            const OverdueProjects(),
          ],
        ),
      ),
    );
  }
}

/// New task in the open project (or the default one), same flow as Ctrl+N.
class NewTaskButton extends StatelessWidget {
  const NewTaskButton({super.key});

  @override
  Widget build(BuildContext context) {
    final notifier = TasksScope.of(context);
    return FilledButton(
      onPressed: () => openCreateTask(context, notifier),
      // Large text scales the button down instead of overflowing a narrow panel.
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.add, size: 18),
            const SizedBox(width: 6),
            const Text(AppStrings.newTaskAction),
            const SizedBox(width: 10),
            Keycap('Ctrl N', onFill: true),
          ],
        ),
      ),
    );
  }
}

class NewProjectButton extends StatelessWidget {
  const NewProjectButton({super.key});

  @override
  Widget build(BuildContext context) {
    return FilledButton.icon(
      onPressed: () => showNewProjectDialog(context),
      icon: const Icon(Icons.add, size: 18),
      label: const Text(AppStrings.newProjectAction),
    );
  }
}

/// Opens the Trash on the Tasks tab, for the open project when there is one.
class TasksTrashButton extends StatelessWidget {
  const TasksTrashButton({super.key, this.compact = false});

  /// A small icon button labelled "Trash" (tooltip and screen reader), for the
  /// list header when the side panel is not showing the actions.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final selection = TasksScope.of(context).state.selection;
    void open() => AppChrome.maybeOf(context)?.openTrash(
      TrashRequest(
        tab: TrashKind.task,
        projectId: selection is ProjectSelection ? selection.projectId : null,
      ),
    );
    const icon = Icon(Icons.delete_outline, size: 18);
    return compact
        ? IconButton(tooltip: AppStrings.trashOpen, onPressed: open, icon: icon)
        : OutlinedButton.icon(
            onPressed: open,
            icon: icon,
            label: const Text(AppStrings.trashOpenTasks),
          );
  }
}

/// Opens the Trash on the Projects tab.
class ProjectsTrashButton extends StatelessWidget {
  const ProjectsTrashButton({super.key});

  @override
  Widget build(BuildContext context) {
    return OutlinedButton.icon(
      onPressed: () =>
          AppChrome.maybeOf(context)
              ?.openTrash(const TrashRequest(tab: TrashKind.project)),
      icon: const Icon(Icons.delete_outline, size: 18),
      label: const Text(AppStrings.trashOpenProjects),
    );
  }
}

/// The projects that have overdue tasks, each opening that project. Nothing is
/// shown when no project has any.
class OverdueProjects extends StatelessWidget {
  const OverdueProjects({super.key});

  @override
  Widget build(BuildContext context) {
    final notifier = TasksScope.of(context);
    final state = notifier.state;
    final c = NexoraColors.of(context);
    final rows = [
      for (final project in state.projects)
        (project: project, overdue: state.projectCounts(project.id).overdue),
    ].where((r) => r.overdue > 0).toList();
    if (rows.isEmpty) {
      return const SizedBox.shrink();
    }
    return Column(
      key: const ValueKey('overdue-projects'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 20),
        Text(
          AppStrings.projectsOverdueHeading.toUpperCase(),
          style: NexoraText.overline.copyWith(color: c.textMuted),
        ),
        const SizedBox(height: 6),
        for (final r in rows)
          InkWell(
            key: ValueKey('overdue-project-${r.project.id}'),
            borderRadius: BorderRadius.circular(8),
            onTap: () => notifier.selectProject(r.project.id),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 36),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        r.project.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: NexoraText.body.copyWith(color: c.text1),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      AppStrings.overdueInProject(r.overdue),
                      style: NexoraText.label.copyWith(color: c.statusOverdue),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}

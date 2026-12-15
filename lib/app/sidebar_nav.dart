import 'package:flutter/material.dart';
import 'package:nexora/app/theme.dart';
import 'package:nexora/features/tasks/application/nav_selection.dart';
import 'package:nexora/features/tasks/domain/smart_view.dart';
import 'package:nexora/features/tasks/presentation/delete_flow.dart';
import 'package:nexora/features/tasks/presentation/focus_ring.dart';
import 'package:nexora/features/tasks/presentation/strings/app_strings.dart';
import 'package:nexora/features/tasks/presentation/tasks_scope.dart';
import 'package:nexora/features/tasks/presentation/theme/nexora_colors.dart';

import 'account_actions.dart';
import 'account_panel.dart';
import 'conflict_panel.dart';
import 'nav_tile.dart';
import 'project_tile.dart';
import 'smart_view_tile.dart';
import 'sync_card.dart';
import 'sync_panel.dart';

/// Left pane: brand, views, projects, and the sync card pinned at the bottom.
/// Counts come from the workspace.
class SidebarNav extends StatefulWidget {
  const SidebarNav({
    super.key,
    this.syncPanel,
    this.accountPanel,
    this.importPanel,
    this.conflictPanel,
  });

  final SyncPanel? syncPanel;
  final AccountPanel? accountPanel;
  final ImportPanel? importPanel;
  final ConflictPanel? conflictPanel;

  @override
  State<SidebarNav> createState() => _SidebarNavState();
}

class _SidebarNavState extends State<SidebarNav> {
  /// The project list can be folded away; the Projects overview stays reachable.
  bool _projectsCollapsed = false;

  @override
  Widget build(BuildContext context) {
    final notifier = TasksScope.of(context);
    final state = notifier.state;
    final selection = state.selection;
    final c = NexoraColors.of(context);

    return DecoratedBox(
      decoration: BoxDecoration(
        color: c.panel,
        border: Border(right: BorderSide(color: c.border)),
      ),
      child: Column(
        children: [
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(12, 18, 12, 12),
              children: [
                const _BrandRow(),
                const SizedBox(height: 18),
                _SectionHeading(label: AppStrings.viewsHeader),
                NavTile(
                  key: const ValueKey('nav-dashboard'),
                  icon: Icons.home_outlined,
                  label: AppStrings.dashboardTitle,
                  count: -1,
                  selected: selection is DashboardSelection,
                  onTap: notifier.selectDashboard,
                ),
                for (final view in SmartView.values)
                  SmartViewTile(
                    key: ValueKey('nav-${view.name}'),
                    view: view,
                    count: state.countFor(SmartViewSelection(view)),
                    selected:
                        selection is SmartViewSelection &&
                        selection.view == view,
                    onTap: () => notifier.selectView(view),
                  ),
                const SizedBox(height: 16),
                _ProjectsHeading(
                  selected: selection is ProjectsSelection,
                  collapsed: _projectsCollapsed,
                  onOpen: notifier.selectProjects,
                  onToggle: () =>
                      setState(() => _projectsCollapsed = !_projectsCollapsed),
                  onNew: () => showNewProjectDialog(context),
                ),
                if (!_projectsCollapsed)
                  for (var i = 0; i < state.projects.length; i++)
                    ProjectTile(
                      key: ValueKey('nav-project-${state.projects[i].id}'),
                      project: state.projects[i],
                      index: i,
                      count: state.countFor(
                        ProjectSelection(state.projects[i].id),
                      ),
                      selected:
                          selection is ProjectSelection &&
                          selection.projectId == state.projects[i].id,
                      onTap: () => notifier.selectProject(state.projects[i].id),
                      trailing:
                          selection is ProjectSelection &&
                              selection.projectId == state.projects[i].id
                          ? _ProjectMenu(
                              projectId: state.projects[i].id,
                              canDelete: state.projects.length > 1,
                            )
                          : null,
                    ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: SyncCard(
              syncPanel: widget.syncPanel,
              accountPanel: widget.accountPanel,
              importPanel: widget.importPanel,
              conflictPanel: widget.conflictPanel,
            ),
          ),
        ],
      ),
    );
  }
}

class _BrandRow extends StatelessWidget {
  const _BrandRow();

  @override
  Widget build(BuildContext context) {
    final c = NexoraColors.of(context);
    return Row(
      children: [
        Container(
          width: 28,
          height: 28,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: c.accentBlue,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            AppStrings.brandMark,
            style: TextStyle(
              fontFamily: nexoraDisplayFont,
              fontFamilyFallback: nexoraFontFallback,
              fontWeight: FontWeight.w700,
              fontSize: 16,
              color: c.onAccent,
              height: 1,
            ),
          ),
        ),
        const SizedBox(width: 10),
        Text(
          AppStrings.appName,
          style: NexoraText.titleDialog.copyWith(color: c.text1),
        ),
      ],
    );
  }
}

/// The "Projects" heading: the label opens the Projects overview, the arrow
/// folds the project list, and + creates a project.
class _ProjectsHeading extends StatelessWidget {
  const _ProjectsHeading({
    required this.selected,
    required this.collapsed,
    required this.onOpen,
    required this.onToggle,
    required this.onNew,
  });

  final bool selected;
  final bool collapsed;
  final VoidCallback onOpen;
  final VoidCallback onToggle;
  final VoidCallback onNew;

  @override
  Widget build(BuildContext context) {
    final c = NexoraColors.of(context);
    return SizedBox(
      height: 34,
      child: Row(
        children: [
          IconButton(
            key: const ValueKey('nav-projects-toggle'),
            tooltip: collapsed
                ? AppStrings.expandProjects
                : AppStrings.collapseProjects,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints.tightFor(width: 28, height: 28),
            icon: Icon(
              collapsed ? Icons.chevron_right : Icons.expand_more,
              size: 18,
              color: c.textMuted,
            ),
            onPressed: onToggle,
          ),
          Expanded(
            child: FocusRing(
              radius: 8,
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  key: const ValueKey('nav-projects'),
                  borderRadius: BorderRadius.circular(8),
                  hoverColor: c.surface,
                  onTap: onOpen,
                  child: Ink(
                    height: 30,
                    decoration: BoxDecoration(
                      color: selected ? c.surface2 : null,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: selected ? c.borderStrong : Colors.transparent,
                      ),
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        AppStrings.projectsHeader.toUpperCase(),
                        style: NexoraText.overline.copyWith(
                          color: selected ? c.text1 : c.textMuted,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          IconButton(
            key: const ValueKey('nav-new-project'),
            tooltip: AppStrings.newProjectAction,
            icon: const Icon(Icons.add, size: 18),
            onPressed: onNew,
          ),
        ],
      ),
    );
  }
}

class _SectionHeading extends StatelessWidget {
  const _SectionHeading({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final c = NexoraColors.of(context);
    return SizedBox(
      height: 30,
      child: Row(
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 10),
            child: Text(
              label.toUpperCase(),
              style: NexoraText.overline.copyWith(color: c.textMuted),
            ),
          ),
        ],
      ),
    );
  }
}

/// The selected project's "more" menu. Delete is disabled for the last project.
class _ProjectMenu extends StatelessWidget {
  const _ProjectMenu({required this.projectId, required this.canDelete});

  final String projectId;
  final bool canDelete;

  @override
  Widget build(BuildContext context) {
    final c = NexoraColors.of(context);
    return PopupMenuButton<String>(
      key: const ValueKey('project-menu'),
      tooltip: AppStrings.moreActions,
      padding: EdgeInsets.zero,
      iconSize: 18,
      icon: Icon(Icons.more_horiz, size: 18, color: c.text2),
      onSelected: (_) => deleteProjectWithConfirmation(
        context,
        TasksScope.of(context),
        projectId,
      ),
      itemBuilder: (context) => [
        PopupMenuItem<String>(
          key: const ValueKey('delete-project'),
          value: 'delete',
          enabled: canDelete,
          child: Text(
            AppStrings.deleteProjectAction,
            style: TextStyle(color: canDelete ? c.statusOverdue : null),
          ),
        ),
      ],
    );
  }
}

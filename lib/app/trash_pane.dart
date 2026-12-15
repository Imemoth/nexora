import 'package:flutter/material.dart';
import 'package:nexora/app/theme.dart';
import 'package:nexora/core/result.dart';
import 'package:nexora/features/tasks/domain/trash_entry.dart';
import 'package:nexora/features/tasks/presentation/delete_flow.dart';
import 'package:nexora/features/tasks/presentation/focus_ring.dart';
import 'package:nexora/features/tasks/presentation/strings/app_strings.dart';
import 'package:nexora/features/tasks/presentation/tasks_notifier.dart';
import 'package:nexora/features/tasks/presentation/tasks_scope.dart';
import 'package:nexora/features/tasks/presentation/theme/nexora_colors.dart';

/// The Trash (ADR 0005): the items moved here, restorable with their original
/// ids, in a Tasks tab and a Projects tab. Deleting for good happens only here,
/// after its own confirmation. Nothing is emptied automatically.
///
/// It opens from the Tasks list (on the Tasks tab, for the open project with an
/// All projects switch), from the Projects overview (Projects tab) and from the
/// Dashboard (Tasks tab, every project). Going back returns to where it opened.
class TrashPane extends StatefulWidget {
  const TrashPane({
    super.key,
    required this.onBack,
    required this.backLabel,
    required this.synced,
    this.initialTab = TrashKind.task,
    this.projectId,
    this.projectName,
  });

  final VoidCallback onBack;

  /// "Back to Home", "Back to Projects", "Back to Dashboard".
  final String backLabel;

  /// Whether this workspace synchronizes. Only the wording of the confirmation
  /// depends on it.
  final bool synced;

  final TrashKind initialTab;

  /// Set when opened from a project's task list: the Tasks tab shows only that
  /// project until All projects is chosen.
  final String? projectId;
  final String? projectName;

  @override
  State<TrashPane> createState() => _TrashPaneState();
}

class _TrashPaneState extends State<TrashPane> {
  Future<List<TrashEntry>>? _entries;
  late TrashKind _tab = widget.initialTab;
  late bool _onlyProject = widget.projectId != null;
  bool _busy = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _entries ??= TasksScope.of(context).loadTrash();
  }

  void _reload() {
    setState(() {
      _entries = TasksScope.of(context).loadTrash();
    });
  }

  void _say(String text) {
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _restore(TasksNotifier notifier, TrashEntry entry) async {
    if (_busy) {
      return;
    }
    setState(() => _busy = true);
    final result = await notifier.restoreTrashEntry(entry);
    if (!mounted) {
      return;
    }
    setState(() => _busy = false);
    _say(switch (result) {
      Ok() => AppStrings.trashRestored,
      Err(:final error) => AppStrings.errorMessage(error),
    });
    _reload();
  }

  Future<void> _purge(TasksNotifier notifier, TrashEntry entry) async {
    if (_busy) {
      return;
    }
    final confirmed = await confirmDelete(
      context,
      title: AppStrings.trashPurgeTitle(entry.title),
      body: AppStrings.trashPurgeBody(
        entry.taskCount,
        entry.kind == TrashKind.project,
        synced: widget.synced,
      ),
      confirmLabel: AppStrings.trashPurgeConfirm,
    );
    if (!confirmed || !mounted) {
      return;
    }
    setState(() => _busy = true);
    final result = await notifier.purgeTrashEntry(entry);
    if (!mounted) {
      return;
    }
    setState(() => _busy = false);
    _say(switch (result) {
      Ok() => AppStrings.trashPurged,
      Err(:final error) => AppStrings.errorMessage(error),
    });
    _reload();
  }

  @override
  Widget build(BuildContext context) {
    final notifier = TasksScope.of(context);
    final c = NexoraColors.of(context);
    return FutureBuilder<List<TrashEntry>>(
      future: _entries,
      builder: (context, snapshot) {
        final everything = snapshot.data ?? const <TrashEntry>[];
        // The project filter narrows tasks only; projects are never filtered.
        final all = [
          for (final e in everything)
            if (!_onlyProject ||
                e.kind == TrashKind.project ||
                e.projectId == widget.projectId)
              e,
        ];
        final shown = [
          for (final e in all)
            if (e.kind == _tab) e,
        ];
        final tasks = all.where((e) => e.kind == TrashKind.task).length;
        final projects = all.length - tasks;
        return ListView(
          key: const ValueKey('trash-pane'),
          children: [
            Row(
              children: [
                TextButton.icon(
                  key: const ValueKey('trash-back'),
                  onPressed: widget.onBack,
                  icon: const Icon(Icons.arrow_back, size: 18),
                  label: Text(widget.backLabel),
                ),
              ],
            ),
            Text(
              AppStrings.trashTitle,
              key: const ValueKey('trash-title'),
              style: NexoraText.titlePage.copyWith(color: c.text1),
            ),
            const SizedBox(height: 2),
            Text(
              AppStrings.trashNote,
              style: NexoraText.caption.copyWith(color: c.textMuted),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              children: [
                ChoiceChip(
                  key: const ValueKey('trash-tab-tasks'),
                  label: Text(
                    AppStrings.trashTab(AppStrings.trashTasksTab, tasks),
                  ),
                  selected: _tab == TrashKind.task,
                  onSelected: (_) => setState(() => _tab = TrashKind.task),
                ),
                ChoiceChip(
                  key: const ValueKey('trash-tab-projects'),
                  label: Text(
                    AppStrings.trashTab(AppStrings.trashProjectsTab, projects),
                  ),
                  selected: _tab == TrashKind.project,
                  onSelected: (_) => setState(() => _tab = TrashKind.project),
                ),
              ],
            ),
            if (widget.projectId != null) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: [
                  ChoiceChip(
                    key: const ValueKey('trash-scope-project'),
                    label: Text(
                      AppStrings.trashOnlyProject(widget.projectName ?? ''),
                    ),
                    selected: _onlyProject,
                    onSelected: (_) => setState(() => _onlyProject = true),
                  ),
                  ChoiceChip(
                    key: const ValueKey('trash-scope-all'),
                    label: const Text(AppStrings.trashAllProjects),
                    selected: !_onlyProject,
                    onSelected: (_) => setState(() => _onlyProject = false),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 16),
            if (snapshot.connectionState != ConnectionState.done)
              const SizedBox.shrink()
            else if (shown.isEmpty)
              Text(
                _tab == TrashKind.task
                    ? AppStrings.trashEmptyTasks
                    : AppStrings.trashEmptyProjects,
                key: const ValueKey('trash-empty'),
                style: NexoraText.body.copyWith(color: c.text2),
              ),
            for (final entry in shown)
              _TrashCard(
                key: ValueKey('trash-entry-${entry.id}'),
                entry: entry,
                busy: _busy,
                onRestore: () => _restore(notifier, entry),
                onPurge: () => _purge(notifier, entry),
              ),
          ],
        );
      },
    );
  }
}

class _TrashCard extends StatelessWidget {
  const _TrashCard({
    super.key,
    required this.entry,
    required this.busy,
    required this.onRestore,
    required this.onPurge,
  });

  final TrashEntry entry;
  final bool busy;
  final VoidCallback onRestore;
  final VoidCallback onPurge;

  @override
  Widget build(BuildContext context) {
    final c = NexoraColors.of(context);
    final blocked = entry.blockedBy;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: c.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: c.border),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      entry.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: NexoraText.bodyStrong.copyWith(color: c.text1),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      AppStrings.trashEntryMeta(
                        entry.taskCount,
                        entry.projectName,
                      ),
                      style: NexoraText.caption.copyWith(color: c.textMuted),
                    ),
                    if (blocked != null)
                      Text(
                        AppStrings.trashBlocked(blocked),
                        key: ValueKey('trash-blocked-${entry.id}'),
                        style: NexoraText.caption.copyWith(color: c.text2),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              FocusRing(
                radius: 10,
                child: FilledButton.tonal(
                  key: ValueKey('trash-restore-${entry.id}'),
                  onPressed: busy || !entry.canRestore ? null : onRestore,
                  child: const Text(AppStrings.trashRestore),
                ),
              ),
              const SizedBox(width: 8),
              TextButton(
                key: ValueKey('trash-purge-${entry.id}'),
                onPressed: busy ? null : onPurge,
                style: TextButton.styleFrom(foregroundColor: c.statusOverdue),
                child: const Text(AppStrings.trashDeleteForever),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

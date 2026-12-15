import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:nexora/core/result.dart';
import 'package:nexora/features/tasks/application/nav_selection.dart';
import 'package:nexora/features/tasks/application/workspace_error.dart';
import 'package:nexora/app/theme.dart';
import 'package:nexora/features/tasks/domain/parent_choices.dart';
import 'package:nexora/features/tasks/domain/task.dart';

import 'strings/app_strings.dart';
import 'tasks_notifier.dart';
import 'theme/nexora_colors.dart';

/// Opens the create dialog. With [parentId] it creates a subtask under that
/// task. Without it, it creates a root task in a project.
Future<bool?> showCreateTaskDialog(
  BuildContext context,
  TasksNotifier notifier, {
  String? parentId,
  String? parentTitle,
  String? subtaskProjectId,
}) {
  return showDialog<bool>(
    context: context,
    builder: (_) => CreateTaskDialog(
      notifier: notifier,
      parentId: parentId,
      parentTitle: parentTitle,
      subtaskProjectId: subtaskProjectId,
    ),
  );
}

/// The open list of the project and parent pickers: it never grows past six
/// full rows (a long list scrolls inside it) so it cannot cover the dialog, also
/// at 150 % scaling and in a short window. It takes the dialog family's colour
/// and corner radius instead of the plain canvas colour.
const double _pickerRowHeight = 44;
const double _pickerMenuMaxHeight = 264;
const double _parentMenuMaxHeight = 6 * _pickerRowHeight + 16;
const double _pickerMenuRadius = 12;

/// Creates a root task or a subtask. A validation or save error keeps the
/// dialog open with the typed title. A creation that opens the unsaved-change
/// gate closes this dialog, and the gate takes over.
class CreateTaskDialog extends StatefulWidget {
  const CreateTaskDialog({
    super.key,
    required this.notifier,
    this.parentId,
    this.parentTitle,
    this.subtaskProjectId,
  });

  final TasksNotifier notifier;
  final String? parentId;
  final String? parentTitle;

  /// A subtask dialog opened with no parent chosen yet: the project whose tasks
  /// are offered as parents. Ignored when [parentId] is set.
  final String? subtaskProjectId;

  @override
  State<CreateTaskDialog> createState() => _CreateTaskDialogState();
}

class _CreateTaskDialogState extends State<CreateTaskDialog> {
  final TextEditingController _title = TextEditingController();
  final FocusNode _titleFocus = FocusNode(debugLabel: 'create-title');
  late String _projectId = _initialProjectId();
  late String? _parentId = widget.parentId;
  String? _error;
  bool _busy = false;

  bool get _isSubtask =>
      widget.parentId != null || widget.subtaskProjectId != null;

  /// The project a subtask goes into: the one of the opening task, or the one
  /// the dialog was opened for.
  String? get _subtaskProjectId {
    final origin = widget.parentId;
    if (origin != null) {
      return widget.notifier.state.tasks[origin]?.projectId;
    }
    return widget.subtaskProjectId;
  }

  String _initialProjectId() {
    final selection = widget.notifier.state.selection;
    if (selection is ProjectSelection) {
      return selection.projectId;
    }
    final projects = widget.notifier.state.projects;
    return projects.isEmpty ? '' : projects.first.id;
  }

  @override
  void dispose() {
    _title.dispose();
    _titleFocus.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy || (_isSubtask && _parentId == null)) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final Result<Task, WorkspaceError> result;
    final parentId = _parentId;
    if (parentId != null) {
      result = await widget.notifier.createSubtask(
        title: _title.text,
        parentId: parentId,
      );
    } else {
      result = await widget.notifier.createRootTask(
        title: _title.text,
        projectId: _projectId,
      );
    }
    if (!mounted) {
      return;
    }
    switch (result) {
      case Ok():
        final messenger = ScaffoldMessenger.maybeOf(context);
        final gateOpened = widget.notifier.state.pending != null;
        // true tells the caller a task was created, so focus can move to it.
        Navigator.of(context).pop(true);
        if (!gateOpened) {
          messenger?.showSnackBar(
            const SnackBar(content: Text(AppStrings.taskCreated)),
          );
        }
      case Err(:final error):
        setState(() {
          _busy = false;
          _error = AppStrings.errorMessage(error);
        });
    }
  }

  @override
  Widget build(BuildContext context) {
    final projects = widget.notifier.state.projects;
    final canCreate = _isSubtask ? _parentId != null : projects.isNotEmpty;
    final title = FocusTraversalOrder(
      order: const NumericFocusOrder(2),
      child: TextField(
        key: const ValueKey('create-title'),
        controller: _title,
        // Creating is the point of the dialog: the title is ready to type into
        // (the default project or parent is already chosen), and Enter creates.
        // With no parent chosen yet the picker has focus first, and choosing
        // one moves focus here.
        focusNode: _titleFocus,
        autofocus: !_isSubtask || _parentId != null,
        onSubmitted: (_) => _submit(),
        decoration: InputDecoration(
          labelText: AppStrings.fieldTitle,
          errorText: _error,
          border: const OutlineInputBorder(),
        ),
      ),
    );
    // Tab order is the visual order: Project (or the parent), Title, Cancel,
    // Create. Shift+Tab from the title reaches the project.
    return FocusTraversalGroup(
      policy: OrderedTraversalPolicy(),
      child: AlertDialog(
        title: Text(
          _isSubtask ? AppStrings.newSubtaskTitle : AppStrings.newTaskTitle,
        ),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (_isSubtask) ...[
                _SubtaskProjectLine(
                  name: widget.notifier.state.projects
                      .where((p) => p.id == _subtaskProjectId)
                      .map((p) => p.name)
                      .firstOrNull,
                ),
                FocusTraversalOrder(
                  order: const NumericFocusOrder(1),
                  child: _ParentPicker(
                    notifier: widget.notifier,
                    projectId: _subtaskProjectId ?? '',
                    value: _parentId,
                    onChanged: (id) {
                      setState(() => _parentId = id);
                      _titleFocus.requestFocus();
                      // The dropdown may give focus back to its own field while
                      // it closes (a choice made with Enter); Title wins.
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (mounted) {
                          _titleFocus.requestFocus();
                        }
                      });
                    },
                  ),
                ),
                const SizedBox(height: 14),
                title,
              ] else ...[
                if (projects.isNotEmpty) ...[
                  Text(
                    AppStrings.fieldProject,
                    style: Theme.of(context).textTheme.labelMedium,
                  ),
                  FocusTraversalOrder(
                    order: const NumericFocusOrder(1),
                    child: DropdownButton<String>(
                      key: const ValueKey('create-project'),
                      isExpanded: true,
                      menuMaxHeight: _pickerMenuMaxHeight,
                      borderRadius: BorderRadius.circular(_pickerMenuRadius),
                      dropdownColor: NexoraColors.of(context).surface2,
                      value: _projectId,
                      items: [
                        for (final project in projects)
                          DropdownMenuItem<String>(
                            value: project.id,
                            child: Text(
                              project.name,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: (value) {
                        if (value != null) {
                          setState(() => _projectId = value);
                        }
                      },
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                title,
              ],
            ],
          ),
        ),
        actions: [
          FocusTraversalOrder(
            order: const NumericFocusOrder(3),
            child: TextButton(
              key: const ValueKey('create-cancel'),
              onPressed: () => Navigator.of(context).pop(),
              child: const Text(AppStrings.cancelAction),
            ),
          ),
          FocusTraversalOrder(
            order: const NumericFocusOrder(4),
            child: FilledButton(
              key: const ValueKey('create-submit'),
              onPressed: canCreate && !_busy ? _submit : null,
              child: const Text(AppStrings.createAction),
            ),
          ),
        ],
      ),
    );
  }
}

/// "Project: Home", the fixed context of a subtask dialog.
class _SubtaskProjectLine extends StatelessWidget {
  const _SubtaskProjectLine({required this.name});

  final String? name;

  @override
  Widget build(BuildContext context) {
    final label = name;
    if (label == null) {
      return const SizedBox.shrink();
    }
    final c = NexoraColors.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Text(
        '${AppStrings.fieldProject}: $label',
        key: const ValueKey('create-parent-project'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: NexoraText.caption.copyWith(color: c.textMuted),
      ),
    );
  }
}

/// Parent of a new subtask: a labelled, single-line, searchable picker. Only
/// the tasks of the current project are offered (the hierarchy rules of
/// [subtaskParentChoices] apply). The open list takes the picker's width, has
/// rounded corners, scrolls inside itself and shows at most six full rows. Each
/// choice shows its ancestry so same-named tasks can be told apart.
class _ParentPicker extends StatefulWidget {
  const _ParentPicker({
    required this.notifier,
    required this.projectId,
    required this.value,
    required this.onChanged,
  });

  final TasksNotifier notifier;
  final String projectId;
  final String? value;
  final ValueChanged<String> onChanged;

  @override
  State<_ParentPicker> createState() => _ParentPickerState();
}

class _ParentPickerState extends State<_ParentPicker> {
  late final FocusNode _focus = FocusNode(
    debugLabel: 'create-parent',
    onKeyEvent: _onKey,
  );

  /// The menu's controller, picked up from inside the field (the dropdown does
  /// not expose it).
  MenuController? _menu;

  /// The dropdown moves through its list with the arrow keys only while it is
  /// open. A closed picker opens on Arrow Down, Arrow Up or Enter instead of
  /// ignoring them.
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final menu = _menu;
    if (event is KeyUpEvent ||
        menu == null ||
        menu.isOpen ||
        !(event.logicalKey == LogicalKeyboardKey.arrowDown ||
            event.logicalKey == LogicalKeyboardKey.arrowUp ||
            event.logicalKey == LogicalKeyboardKey.enter)) {
      return KeyEventResult.ignored;
    }
    menu.open();
    return KeyEventResult.handled;
  }

  @override
  void initState() {
    super.initState();
    if (widget.value == null) {
      // No parent chosen yet: the picker is the first thing to act on.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _focus.requestFocus();
        }
      });
    }
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  static String _path(ParentChoice choice) =>
      AppStrings.parentChoiceSummary([...choice.ancestors, choice.task.title]);

  @override
  Widget build(BuildContext context) {
    final c = NexoraColors.of(context);
    final choices = subtaskParentChoices(
      tasks: widget.notifier.state.tasks.values,
      projectId: widget.projectId,
    );
    final selected = choices
        .where((ch) => ch.task.id == widget.value)
        .firstOrNull;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          AppStrings.fieldParentTask,
          key: const ValueKey('create-parent-label'),
          style: NexoraText.label.copyWith(color: c.text2),
        ),
        const SizedBox(height: 6),
        DropdownMenu<String>(
          key: const ValueKey('create-parent'),
          focusNode: _focus,
          expandedInsets: EdgeInsets.zero,
          enabled: choices.isNotEmpty,
          enableFilter: true,
          requestFocusOnTap: true,
          menuHeight: _parentMenuMaxHeight,
          hintText: choices.isEmpty
              ? AppStrings.parentNone
              : AppStrings.parentSearchHint,
          initialSelection: selected?.task.id,
          textStyle: NexoraText.body.copyWith(color: c.text1),
          trailingIcon: Builder(
            builder: (ctx) {
              _menu = MenuController.maybeOf(ctx);
              return const Icon(Icons.arrow_drop_down);
            },
          ),
          selectedTrailingIcon: const Icon(Icons.arrow_drop_up),
          inputDecorationTheme: InputDecorationTheme(
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 12,
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(_pickerMenuRadius),
            ),
          ),
          menuStyle: MenuStyle(
            backgroundColor: WidgetStatePropertyAll(c.surface2),
            surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
            padding: const WidgetStatePropertyAll(
              EdgeInsets.symmetric(vertical: 8),
            ),
            shape: WidgetStatePropertyAll(
              RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(_pickerMenuRadius),
                side: BorderSide(color: c.border),
              ),
            ),
          ),
          filterCallback: (entries, filter) {
            final needle = filter.trim().toLowerCase();
            if (needle.isEmpty) {
              return entries;
            }
            return [
              for (final entry in entries)
                if (entry.label.toLowerCase().contains(needle)) entry,
            ];
          },
          dropdownMenuEntries: [
            for (final choice in choices)
              DropdownMenuEntry<String>(
                value: choice.task.id,
                // The label is the full path: it is what the field shows after
                // a choice and what the search matches.
                label: _path(choice),
                labelWidget: Padding(
                  key: ValueKey('create-parent-${choice.task.id}'),
                  padding: EdgeInsets.only(
                    left: choice.depth.clamp(0, 4) * 12.0,
                  ),
                  child: Text.rich(
                    TextSpan(
                      text: choice.task.title,
                      children: [
                        if (choice.ancestors.isNotEmpty)
                          TextSpan(
                            text:
                                '  ${AppStrings.parentChoiceSummary(choice.ancestors)}',
                            style: NexoraText.caption.copyWith(
                              color: c.textMuted,
                            ),
                          ),
                      ],
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                style: ButtonStyle(
                  minimumSize: const WidgetStatePropertyAll(
                    Size(0, _pickerRowHeight),
                  ),
                  maximumSize: const WidgetStatePropertyAll(
                    Size(double.infinity, _pickerRowHeight),
                  ),
                  foregroundColor: WidgetStatePropertyAll(c.text1),
                ),
              ),
          ],
          onSelected: (id) {
            if (id != null) {
              widget.onChanged(id);
            }
          },
        ),
      ],
    );
  }
}

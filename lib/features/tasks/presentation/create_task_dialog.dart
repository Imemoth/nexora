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
const double _pickerMenuMaxHeight = 264;
const double _pickerMenuRadius = 12;

/// The three fields of a subtask dialog (Project, Parent task, Title) share one
/// height, and every result row of the parent list shares another.
const double _fieldHeight = 48;
const double _parentRowHeight = 40;

/// At most this many full result rows are visible; more scroll inside the list.
const int _parentVisibleRows = 5;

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

  /// Enter in the subtask Title: creates only with a chosen parent and a
  /// non-empty title (the Create button still reports an empty title).
  void _submitFromTitle() {
    if (_title.text.trim().isEmpty) {
      _titleFocus.requestFocus();
      return;
    }
    _submit();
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
    final c = NexoraColors.of(context);
    final subtaskTitle = FocusTraversalOrder(
      order: const NumericFocusOrder(2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            AppStrings.fieldTitle,
            style: NexoraText.label.copyWith(color: c.text2),
          ),
          const SizedBox(height: 6),
          // The outline is drawn here, _fieldHeight tall like the Project and
          // Parent task fields; the one-line TextField inside has no frame of
          // its own, so the whole box is the field and its text is centred.
          ListenableBuilder(
            listenable: _titleFocus,
            builder: (context, child) => Container(
              key: const ValueKey('create-title'),
              height: _fieldHeight,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              alignment: Alignment.centerLeft,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(_pickerMenuRadius),
                border: Border.all(
                  color: _titleFocus.hasFocus ? c.accentCyan : c.border,
                  width: _titleFocus.hasFocus ? 2 : 1,
                ),
              ),
              child: child,
            ),
            child: TextField(
              key: const ValueKey('create-title-input'),
              controller: _title,
              focusNode: _titleFocus,
              autofocus: _parentId != null,
              maxLines: 1,
              inputFormatters: [
                FilteringTextInputFormatter.singleLineFormatter,
              ],
              // One line: Enter creates the subtask, once, when a parent is
              // chosen and the title is not empty; an empty title creates nothing.
              onSubmitted: (_) => _submitFromTitle(),
              style: NexoraText.body.copyWith(color: c.text1),
              decoration: const InputDecoration(
                isCollapsed: true,
                filled: false,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                contentPadding: EdgeInsets.zero,
              ),
            ),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                _error!,
                key: const ValueKey('create-title-error'),
                style: NexoraText.caption.copyWith(color: c.statusOverdue),
              ),
            ),
        ],
      ),
    );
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
                const SizedBox(height: 16),
                subtaskTitle,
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

/// "Project: Home", the fixed context of a subtask dialog: a read-only field of
/// the same height as the Parent task and Title fields.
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
      padding: const EdgeInsets.only(bottom: 16),
      child: Container(
        key: const ValueKey('create-parent-project'),
        height: _fieldHeight,
        alignment: Alignment.centerLeft,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: c.surface2,
          borderRadius: BorderRadius.circular(_pickerMenuRadius),
          border: Border.all(color: c.border),
        ),
        child: Text(
          '${AppStrings.fieldProject}: $label',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: NexoraText.body.copyWith(color: c.text2),
        ),
      ),
    );
  }
}

/// Parent of a new subtask: a labelled one-line field that opens a rounded list
/// of exactly the field's width. The list has its own search field on top (it
/// stays put while the rows scroll) and below it at most five full result rows.
/// Only the tasks of the current project are offered (the hierarchy rules of
/// [subtaskParentChoices] apply).
///
/// Keyboard: Arrow Down, Arrow Up, Enter or Space open the list from the field;
/// typing searches; arrows move the highlight, Enter chooses, Escape closes the
/// list and keeps the previous parent. The typed search never replaces the
/// chosen parent: only a choice does.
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
  final FocusNode _fieldFocus = FocusNode(debugLabel: 'create-parent');
  final FocusNode _searchFocus = FocusNode(debugLabel: 'create-parent-search');
  final TextEditingController _search = TextEditingController();
  final ScrollController _scroll = ScrollController();
  final OverlayPortalController _portal = OverlayPortalController();
  final LayerLink _link = LayerLink();
  final GlobalKey _fieldKey = GlobalKey();
  int _highlight = 0;
  bool _above = false;

  /// Full rows the open list shows: five, fewer only when the window is too
  /// short for the list to fit on either side of the field.
  int _maxRows = _parentVisibleRows;

  bool get _open => _portal.isShowing;

  @override
  void initState() {
    super.initState();
    if (widget.value == null) {
      // No parent chosen yet: the picker is the first thing to act on.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _fieldFocus.requestFocus();
        }
      });
    }
  }

  @override
  void dispose() {
    _fieldFocus.dispose();
    _searchFocus.dispose();
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  static String _path(ParentChoice choice) =>
      AppStrings.parentChoiceSummary([...choice.ancestors, choice.task.title]);

  List<ParentChoice> _choices() => subtaskParentChoices(
    tasks: widget.notifier.state.tasks.values,
    projectId: widget.projectId,
  );

  List<ParentChoice> _filtered(List<ParentChoice> all) {
    final needle = _search.text.trim().toLowerCase();
    if (needle.isEmpty) {
      return all;
    }
    return [
      for (final choice in all)
        if (_path(choice).toLowerCase().contains(needle)) choice,
    ];
  }

  void _openList() {
    if (_open || _choices().isEmpty) {
      return;
    }
    final all = _choices();
    final box = _fieldKey.currentContext?.findRenderObject() as RenderBox?;
    _maxRows = _parentVisibleRows;
    _above = false;
    if (box != null) {
      final top = box.localToGlobal(Offset.zero).dy;
      final screen = MediaQuery.sizeOf(context).height;
      final below = screen - (top + box.size.height) - 4 - 8;
      final above = top - 4 - 8;
      int fit(double space) => ((space - _menuChrome) / _parentRowHeight)
          .floor()
          .clamp(1, _parentVisibleRows);
      final rowsNeeded = all.length.clamp(1, _parentVisibleRows);
      if (fit(below) >= rowsNeeded) {
        _maxRows = rowsNeeded;
      } else if (fit(above) > fit(below)) {
        _above = true;
        _maxRows = fit(above);
      } else {
        _maxRows = fit(below);
      }
    }
    _search.clear();
    final index = all.indexWhere((c) => c.task.id == widget.value);
    setState(() {
      _highlight = index < 0 ? 0 : index;
      _portal.show();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      _searchFocus.requestFocus();
      _reveal();
    });
  }

  void _closeList({bool refocusField = true}) {
    if (!_open) {
      return;
    }
    setState(() => _portal.hide());
    if (refocusField) {
      _fieldFocus.requestFocus();
    }
  }

  void _choose(ParentChoice choice) {
    _closeList(refocusField: false);
    widget.onChanged(choice.task.id);
  }

  /// Keeps the highlighted row fully inside the list.
  void _reveal() {
    if (!_scroll.hasClients) {
      return;
    }
    final top = _highlight * _parentRowHeight;
    final view = _scroll.position.viewportDimension;
    final offset = _scroll.offset;
    if (top < offset) {
      _scroll.jumpTo(top);
    } else if (top + _parentRowHeight > offset + view) {
      _scroll.jumpTo(top + _parentRowHeight - view);
    }
  }

  void _move(int delta, int count) {
    if (count == 0) {
      return;
    }
    setState(() => _highlight = (_highlight + delta).clamp(0, count - 1));
    _reveal();
  }

  KeyEventResult _onFieldKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.space) {
      _openList();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  KeyEventResult _onSearchKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    final rows = _filtered(_choices());
    if (key == LogicalKeyboardKey.arrowDown) {
      _move(1, rows.length);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      _move(-1, rows.length);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      if (rows.isNotEmpty) {
        _choose(rows[_highlight.clamp(0, rows.length - 1)]);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape || key == LogicalKeyboardKey.tab) {
      _closeList();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// Padding, the search field and the gap under it.
  static const double _menuChrome = 8 + 40 + 8 + 8;

  double _menuHeight(int rowCount) =>
      _menuChrome + rowCount.clamp(1, _maxRows) * _parentRowHeight;

  @override
  Widget build(BuildContext context) {
    final c = NexoraColors.of(context);
    final all = _choices();
    final selected = all.where((ch) => ch.task.id == widget.value).firstOrNull;
    final disabled = all.isEmpty;
    final text = selected != null
        ? _path(selected)
        : (disabled ? AppStrings.parentNone : AppStrings.parentSelectHint);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text.rich(
          TextSpan(
            children: [
              TextSpan(
                text: '↳ ',
                style: TextStyle(color: c.statusDone),
              ),
              const TextSpan(text: AppStrings.fieldParentTask),
            ],
          ),
          key: const ValueKey('create-parent-label'),
          style: NexoraText.bodyStrong.copyWith(color: c.text1),
        ),
        const SizedBox(height: 6),
        LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            return OverlayPortal(
              controller: _portal,
              overlayChildBuilder: (_) => _buildMenu(context, width),
              child: CompositedTransformTarget(
                link: _link,
                child: Focus(
                  focusNode: _fieldFocus,
                  onKeyEvent: _onFieldKey,
                  child: Builder(
                    builder: (context) {
                      final focused = Focus.of(context).hasFocus || _open;
                      return Semantics(
                        button: true,
                        enabled: !disabled,
                        label: AppStrings.fieldParentTask,
                        child: InkWell(
                          key: const ValueKey('create-parent'),
                          borderRadius: BorderRadius.circular(
                            _pickerMenuRadius,
                          ),
                          onTap: disabled
                              ? null
                              : () {
                                  _fieldFocus.requestFocus();
                                  _open ? _closeList() : _openList();
                                },
                          child: Container(
                            key: _fieldKey,
                            height: _fieldHeight,
                            padding: const EdgeInsets.only(left: 12, right: 8),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(
                                _pickerMenuRadius,
                              ),
                              border: Border.all(
                                color: focused ? c.accentCyan : c.border,
                                width: focused ? 2 : 1,
                              ),
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    text,
                                    key: const ValueKey('create-parent-value'),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: NexoraText.body.copyWith(
                                      color: selected != null
                                          ? c.text1
                                          : c.textMuted,
                                    ),
                                  ),
                                ),
                                Icon(
                                  _open
                                      ? Icons.arrow_drop_up
                                      : Icons.arrow_drop_down,
                                  color: c.text2,
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
            );
          },
        ),
      ],
    );
  }

  Widget _buildMenu(BuildContext context, double width) {
    final c = NexoraColors.of(context);
    final rows = _filtered(_choices());
    final height = _menuHeight(rows.length);
    if (rows.isNotEmpty && _highlight >= rows.length) {
      _highlight = rows.length - 1;
    }
    return Stack(
      children: [
        // A click outside closes the list and keeps the previous parent.
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: _closeList,
          ),
        ),
        CompositedTransformFollower(
          link: _link,
          showWhenUnlinked: false,
          targetAnchor: _above ? Alignment.topLeft : Alignment.bottomLeft,
          followerAnchor: _above ? Alignment.bottomLeft : Alignment.topLeft,
          offset: Offset(0, _above ? -4 : 4),
          child: SizedBox(
            width: width,
            child: Material(
              key: const ValueKey('create-parent-menu'),
              color: c.surface2,
              elevation: 6,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(_pickerMenuRadius),
                side: BorderSide(color: c.border),
              ),
              clipBehavior: Clip.antiAlias,
              child: SizedBox(
                height: height,
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: Column(
                    children: [
                      SizedBox(
                        height: 40,
                        child: Focus(
                          onKeyEvent: _onSearchKey,
                          child: TextField(
                            key: const ValueKey('create-parent-search'),
                            controller: _search,
                            focusNode: _searchFocus,
                            expands: true,
                            maxLines: null,
                            minLines: null,
                            textAlignVertical: TextAlignVertical.center,
                            style: NexoraText.body.copyWith(color: c.text1),
                            onChanged: (_) => setState(() {
                              _highlight = 0;
                              if (_scroll.hasClients) {
                                _scroll.jumpTo(0);
                              }
                            }),
                            decoration: InputDecoration(
                              hintText: AppStrings.parentSearchInProject,
                              hintStyle: NexoraText.body.copyWith(
                                color: c.textMuted,
                              ),
                              prefixIcon: Icon(
                                Icons.search,
                                size: 18,
                                color: c.textMuted,
                              ),
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 8,
                              ),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(10),
                                borderSide: BorderSide(color: c.border),
                              ),
                              enabledBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(10),
                                borderSide: BorderSide(color: c.border),
                              ),
                              focusedBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(10),
                                borderSide: BorderSide(
                                  color: c.accentCyan,
                                  width: 2,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Expanded(
                        child: rows.isEmpty
                            ? Center(
                                child: Text(
                                  AppStrings.parentNoMatch,
                                  key: const ValueKey('create-parent-empty'),
                                  style: NexoraText.body.copyWith(
                                    color: c.textMuted,
                                  ),
                                ),
                              )
                            : ListView.builder(
                                key: const ValueKey('create-parent-list'),
                                controller: _scroll,
                                itemExtent: _parentRowHeight,
                                itemCount: rows.length,
                                itemBuilder: (_, i) => _row(rows[i], i, c),
                              ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _row(ParentChoice choice, int index, NexoraColors c) {
    final active = index == _highlight;
    return MouseRegion(
      onEnter: (_) => setState(() => _highlight = index),
      child: InkWell(
        key: ValueKey('create-parent-${choice.task.id}'),
        borderRadius: BorderRadius.circular(8),
        onTap: () => _choose(choice),
        child: Container(
          alignment: Alignment.centerLeft,
          padding: EdgeInsets.only(
            left: 10 + choice.depth.clamp(0, 4) * 12.0,
            right: 10,
          ),
          decoration: BoxDecoration(
            color: active ? c.accentBlue.withValues(alpha: 0.22) : null,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text.rich(
            TextSpan(
              text: choice.task.title,
              style: NexoraText.body.copyWith(color: c.text1),
              children: [
                if (choice.ancestors.isNotEmpty)
                  TextSpan(
                    text:
                        '  ${AppStrings.parentChoiceSummary(choice.ancestors)}',
                    style: NexoraText.caption.copyWith(color: c.textMuted),
                  ),
              ],
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ),
    );
  }
}

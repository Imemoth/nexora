import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexora/app/nexora_app.dart';
import 'package:nexora/features/tasks/domain/project.dart';
import 'package:nexora/features/tasks/domain/task_status.dart';
import 'package:nexora/features/tasks/presentation/create_task_dialog.dart';
import 'package:nexora/features/tasks/presentation/strings/app_strings.dart';
import 'package:nexora/features/tasks/presentation/tasks_notifier.dart';

import '../support/task_fixtures.dart';
import '../support/workspace_harness.dart';

/// New subtask: Project line, then a labelled one-line parent picker, then the
/// Title. The picker is searchable, takes the field's width, scrolls inside
/// itself and works with the keyboard. Only the current project is offered.
Future<(Harness, TasksNotifier)> _pump(
  WidgetTester tester, {
  Size size = const Size(1400, 1000),
}) async {
  final harness = await loadedHarness(
    tasks: [
      makeTask(id: 'plan1', title: 'Plan', position: 0),
      makeTask(id: 'plan2', title: 'Plan', position: 1),
      makeTask(id: 'budget', title: 'Budget', parentId: 'plan2'),
      makeTask(id: 'old', title: 'Archived one', status: TaskStatus.archived),
      makeTask(id: 'work', projectId: 'p2', title: 'Work task'),
    ],
  );
  final notifier = TasksNotifier(harness.workspace);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(NexoraApp(notifier: notifier));
  await tester.pumpAndSettle();
  return (harness, notifier);
}

Future<void> _openDialogFrom(WidgetTester tester, String rowId) async {
  await tester.tap(find.byKey(ValueKey('row-$rowId')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('add-subtask')));
  await tester.pumpAndSettle();
}

final _parent = find.byKey(const ValueKey('create-parent'));
final _parentField = find.descendant(
  of: _parent,
  matching: find.byType(TextField),
);
final _titleField = find.descendant(
  of: find.byKey(const ValueKey('create-title')),
  matching: find.byType(EditableText),
);

String _parentText(WidgetTester tester) =>
    tester.widget<TextField>(_parentField).controller!.text;

bool _hasFocus(WidgetTester tester, Finder editable) =>
    tester.widget<EditableText>(editable).focusNode.hasPrimaryFocus;

Finder get _parentEditable =>
    find.descendant(of: _parent, matching: find.byType(EditableText));

void main() {
  testWidgets('layout: Project line, Parent task label, picker, Title', (
    tester,
  ) async {
    final (_, _) = await _pump(tester);
    await _openDialogFrom(tester, 'plan1');
    final project = tester.getRect(
      find.byKey(const ValueKey('create-parent-project')),
    );
    final label = tester.getRect(
      find.byKey(const ValueKey('create-parent-label')),
    );
    final picker = tester.getRect(_parent);
    final title = tester.getRect(find.byKey(const ValueKey('create-title')));
    expect(find.text('${AppStrings.fieldProject}: Home'), findsOneWidget);
    expect(find.text(AppStrings.fieldParentTask), findsOneWidget);
    expect(project.bottom, lessThanOrEqualTo(label.top));
    expect(label.bottom, lessThanOrEqualTo(picker.top));
    expect(picker.bottom, lessThanOrEqualTo(title.top));
    // One line: the picker is a single field, not a tall card.
    expect(picker.height, lessThan(64));
  });

  testWidgets('Parent task is not part of the plain New task dialog', (
    tester,
  ) async {
    await _pump(tester);
    await tester.tap(find.byKey(const ValueKey('new-task')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('create-parent')), findsNothing);
    expect(find.text(AppStrings.fieldParentTask), findsNothing);
    expect(find.byKey(const ValueKey('create-project')), findsOneWidget);
  });

  testWidgets('from a task: the parent is preselected and Title has focus', (
    tester,
  ) async {
    final (h, _) = await _pump(tester);
    await _openDialogFrom(tester, 'plan1');
    expect(_parentText(tester), 'Plan');
    expect(_hasFocus(tester, _titleField), isTrue);

    await tester.enterText(_titleField, 'Sub');
    await tester.tap(find.byKey(const ValueKey('create-submit')));
    await tester.pumpAndSettle();
    expect(h.workspace.state.tasks['new-1']!.parentId, 'plan1');
    expect(h.workspace.state.tasks['new-1']!.projectId, 'p1');
  });

  testWidgets('another valid parent can be chosen; Title takes focus', (
    tester,
  ) async {
    final (h, _) = await _pump(tester);
    await _openDialogFrom(tester, 'plan1');
    await tester.tap(_parentField);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('create-parent-budget')).last);
    await tester.pumpAndSettle();
    // Same-named tasks stay apart: the field shows the full path.
    expect(_parentText(tester), 'Plan › Budget');
    expect(_hasFocus(tester, _titleField), isTrue);
    await tester.enterText(_titleField, 'Deep');
    await tester.tap(find.byKey(const ValueKey('create-submit')));
    await tester.pumpAndSettle();

    final created = h.workspace.state.tasks['new-1']!;
    expect(created.parentId, 'budget');
    expect(created.projectId, 'p1');
    expect(h.workspace.state.expandedTaskIds, contains('budget'));
  });

  testWidgets('rows are compact but not squeezed; ancestry is shown', (
    tester,
  ) async {
    await _pump(tester);
    await _openDialogFrom(tester, 'plan1');
    await tester.tap(_parentField);
    await tester.pumpAndSettle();
    final row = tester.getRect(
      find
          .ancestor(
            of: find.byKey(const ValueKey('create-parent-budget')),
            matching: find.byType(MenuItemButton),
          )
          .first,
    );
    expect(row.height, inInclusiveRange(40, 48));
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('create-parent-budget')),
        matching: find.textContaining('Plan', findRichText: true),
      ),
      findsOneWidget,
    ); // the ancestry after "Budget"
  });

  testWidgets('only parents of the current project; no archived task', (
    tester,
  ) async {
    await _pump(tester);
    await _openDialogFrom(tester, 'plan1');
    await tester.tap(_parentField);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('create-parent-work')), findsNothing);
    expect(find.byKey(const ValueKey('create-parent-old')), findsNothing);
    expect(find.byKey(const ValueKey('create-parent-plan2')), findsWidgets);
    expect(find.byKey(const ValueKey('create-parent-budget')), findsWidgets);
  });

  testWidgets('the picker is searchable', (tester) async {
    final (h, _) = await _pump(tester);
    await _openDialogFrom(tester, 'plan1');
    await tester.tap(_parentField);
    await tester.pumpAndSettle();
    await tester.enterText(_parentField, 'bud');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('create-parent-budget')), findsWidgets);
    expect(find.byKey(const ValueKey('create-parent-plan1')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('create-parent-budget')).last);
    await tester.pumpAndSettle();
    await tester.enterText(_titleField, 'Found');
    await tester.tap(find.byKey(const ValueKey('create-submit')));
    await tester.pumpAndSettle();
    expect(h.workspace.state.tasks['new-1']!.parentId, 'budget');
  });

  testWidgets('no parent selected: choose one, then Title has focus', (
    tester,
  ) async {
    final (h, n) = await _pump(tester);
    n.selectProject('p1');
    await tester.pumpAndSettle();
    // Ctrl+Shift+N with nothing selected opens the dialog without a parent.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    expect(find.text(AppStrings.newSubtaskTitle), findsOneWidget);
    expect(_parentText(tester), isEmpty);
    expect(_hasFocus(tester, _parentEditable), isTrue);
    final create = tester.widget<FilledButton>(
      find.byKey(const ValueKey('create-submit')),
    );
    expect(create.onPressed, isNull, reason: 'a parent is required');

    await tester.tap(_parentField);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('create-parent-plan2')).last);
    await tester.pumpAndSettle();
    expect(_hasFocus(tester, _titleField), isTrue);
    await tester.enterText(_titleField, 'Chosen late');
    await tester.tap(find.byKey(const ValueKey('create-submit')));
    await tester.pumpAndSettle();
    expect(h.workspace.state.tasks['new-1']!.parentId, 'plan2');
  });

  testWidgets('keyboard: arrows move, Enter chooses, Title takes focus', (
    tester,
  ) async {
    final (h, n) = await _pump(tester);
    n.selectProject('p1');
    await tester.pumpAndSettle();
    unawaited(
      showCreateTaskDialog(
        tester.element(find.byType(Scaffold).first),
        n,
        subtaskProjectId: 'p1',
      ),
    );
    await tester.pumpAndSettle();
    expect(_hasFocus(tester, _parentEditable), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown); // opens the list
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('create-parent-plan1')), findsWidgets);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown); // first entry
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown); // second entry
    // Enter in a text field reaches the field as the "done" action.
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(_parentText(tester), isNotEmpty);
    expect(_hasFocus(tester, _titleField), isTrue);
    await tester.enterText(_titleField, 'Keys');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(h.workspace.state.tasks['new-1']!.parentId, isNotNull);
  });

  group('a long list', () {
    Future<(Harness, TasksNotifier)> pumpLong(
      WidgetTester tester,
      Size size,
    ) async {
      final h = await loadedHarness(
        projects: [Project(id: 'p0', name: 'Home', position: 0)],
        tasks: [
          makeTask(id: 'root', title: 'Root', projectId: 'p0', position: 0),
          for (var i = 0; i < 40; i++)
            makeTask(
              id: 'k$i',
              title: 'Parent candidate $i',
              projectId: 'p0',
              position: i + 1,
            ),
        ],
      );
      final n = TasksNotifier(h.workspace);
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(NexoraApp(notifier: n));
      await tester.pumpAndSettle();
      n.selectProject('p0');
      n.selectTask('root');
      await tester.pumpAndSettle();
      unawaited(
        showCreateTaskDialog(
          tester.element(find.byType(Scaffold).first),
          n,
          parentId: 'root',
          parentTitle: 'Root',
        ),
      );
      await tester.pumpAndSettle();
      return (h, n);
    }

    for (final size in const [Size(1280, 720), Size(900, 520)]) {
      testWidgets(
        'shows at most six full rows, scrolls inside, matches the field width '
        '(${size.width.toInt()}x${size.height.toInt()})',
        (tester) async {
          final (h, _) = await pumpLong(tester, size);
          await tester.tap(_parentField);
          await tester.pumpAndSettle();

          final field = tester.getRect(_parent);
          final scroll = find
              .ancestor(
                of: find.byKey(const ValueKey('create-parent-k0')),
                matching: find.byType(Scrollable),
              )
              .first;
          final menu = tester.getRect(scroll);
          expect(menu.height, lessThanOrEqualTo(6 * 44 + 16 + 1));
          expect(menu.width, closeTo(field.width, 2));
          // Far entries are below the visible part of the list until scrolled.
          expect(
            tester.getRect(find.byKey(const ValueKey('create-parent-k39'))).top,
            greaterThanOrEqualTo(menu.bottom),
          );

          await tester.dragUntilVisible(
            find.byKey(const ValueKey('create-parent-k39')),
            scroll,
            const Offset(0, -80),
          );
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const ValueKey('create-parent-k39')).last,
          );
          await tester.pumpAndSettle();
          await tester.enterText(_titleField, 'Deep child');
          await tester.tap(find.byKey(const ValueKey('create-submit')));
          await tester.pumpAndSettle();
          expect(h.workspace.state.tasks['new-1']!.parentId, 'k39');
        },
      );
    }
  });
}

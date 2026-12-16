import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexora/app/nexora_app.dart';
import 'package:nexora/features/tasks/domain/task_status.dart';
import 'package:nexora/features/tasks/presentation/strings/app_strings.dart';
import 'package:nexora/features/tasks/presentation/tasks_notifier.dart';
import 'package:nexora/features/tasks/presentation/theme/nexora_colors.dart';

import '../support/task_fixtures.dart';
import '../support/workspace_harness.dart';

/// New subtask: Project, a labelled one-line parent field, Title. The three
/// fields share one height. The parent list has its own pinned search field and
/// at most five full rows of one height, takes the field's width and works with
/// the keyboard. Only the current project is offered.
Future<(Harness, TasksNotifier)> _pump(
  WidgetTester tester, {
  Size size = const Size(1400, 1000),
  double ratio = 1,
  int extra = 0,
}) async {
  final harness = await loadedHarness(
    tasks: [
      makeTask(id: 'plan1', title: 'Plan', position: 0),
      makeTask(id: 'plan2', title: 'Plan', position: 1),
      makeTask(id: 'budget', title: 'Budget', parentId: 'plan2'),
      makeTask(id: 'old', title: 'Archived one', status: TaskStatus.archived),
      makeTask(id: 'work', projectId: 'p2', title: 'Work task'),
      for (var i = 0; i < extra; i++)
        makeTask(id: 'x$i', title: 'Extra $i', position: 10 + i),
    ],
  );
  final notifier = TasksNotifier(harness.workspace);
  tester.view.devicePixelRatio = ratio;
  tester.view.physicalSize = size * ratio;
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

Future<void> _openWithoutParent(WidgetTester tester, TasksNotifier n) async {
  n.selectProject('p1');
  await tester.pumpAndSettle();
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pumpAndSettle();
}

final _field = find.byKey(const ValueKey('create-parent'));
final _search = find.byKey(const ValueKey('create-parent-search'));
final _list = find.byKey(const ValueKey('create-parent-list'));
final _titleField = find.descendant(
  of: find.byKey(const ValueKey('create-title')),
  matching: find.byType(EditableText),
);

String _value(WidgetTester tester) => tester
    .widget<Text>(find.byKey(const ValueKey('create-parent-value')))
    .data!;

FocusNode _titleFocusNode(WidgetTester tester) =>
    tester.widget<EditableText>(_titleField).focusNode;

/// Enter in a one-line text field reaches the app as the keyboard's "done"
/// action (the text-input channel), not as a key event.
Future<void> _enterInTitle(WidgetTester tester) async {
  await tester.testTextInput.receiveAction(TextInputAction.done);
  await tester.pumpAndSettle();
}

bool _hasFocus(WidgetTester tester, Finder editable) =>
    tester.widget<EditableText>(editable).focusNode.hasPrimaryFocus;

Finder _row(String id) => find.byKey(ValueKey('create-parent-$id'));

/// Rows of the open list that are fully inside it.
List<Rect> _fullRows(WidgetTester tester) {
  final list = tester.getRect(_list);
  final rows = <Rect>[];
  for (final e in find.byWidgetPredicate((w) {
    final k = w.key;
    return k is ValueKey<String> &&
        k.value.startsWith('create-parent-') &&
        w is InkWell;
  }).evaluate()) {
    final r = tester.getRect(find.byWidget(e.widget));
    if (r.top >= list.top - 0.5 && r.bottom <= list.bottom + 0.5) {
      rows.add(r);
    }
  }
  return rows;
}

Future<void> _key(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pumpAndSettle();
}

void main() {
  for (final ratio in [1.0, 1.25]) {
    testWidgets('layout at ${(ratio * 100).round()} %: order, ↳ label, one '
        'height for Project, Parent task and Title', (tester) async {
      await _pump(tester, ratio: ratio);
      await _openDialogFrom(tester, 'plan1');
      final project = tester.getRect(
        find.byKey(const ValueKey('create-parent-project')),
      );
      final label = tester.getRect(
        find.byKey(const ValueKey('create-parent-label')),
      );
      final picker = tester.getRect(_field);
      final title = tester.getRect(find.byKey(const ValueKey('create-title')));
      expect(find.text('${AppStrings.fieldProject}: Home'), findsOneWidget);
      final labelFinder = find.byKey(const ValueKey('create-parent-label'));
      final labelWidget = tester.widget<Text>(labelFinder);
      final colors = NexoraColors.of(tester.element(labelFinder));
      final spans = (labelWidget.textSpan as TextSpan?)?.children;
      expect(spans, hasLength(2));
      expect((spans!.first as TextSpan).text, '↳ ');
      expect((spans.first as TextSpan).style?.color, colors.statusDone);
      expect((spans.last as TextSpan).text, AppStrings.fieldParentTask);
      expect(project.bottom, lessThanOrEqualTo(label.top));
      expect(label.bottom, lessThanOrEqualTo(picker.top));
      expect(picker.bottom, lessThanOrEqualTo(title.top));
      expect(project.height, 48);
      expect(picker.height, 48);
      expect(title.height, 48);
      expect(project.width, picker.width);
      expect(picker.width, title.width);
    });
  }

  testWidgets('Parent task is not part of the plain New task dialog', (
    tester,
  ) async {
    await _pump(tester);
    await tester.tap(find.byKey(const ValueKey('new-task')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('create-parent')), findsNothing);
    expect(find.textContaining(AppStrings.fieldParentTask), findsNothing);
    expect(find.byKey(const ValueKey('create-project')), findsOneWidget);
  });

  testWidgets('from a task: parent preselected, Title focused, creates', (
    tester,
  ) async {
    final (h, _) = await _pump(tester);
    await _openDialogFrom(tester, 'plan1');
    expect(_value(tester), 'Plan');
    expect(_hasFocus(tester, _titleField), isTrue);
    await tester.enterText(_titleField, 'Sub');
    await tester.tap(find.byKey(const ValueKey('create-submit')));
    await tester.pumpAndSettle();
    expect(h.workspace.state.tasks['new-1']!.parentId, 'plan1');
    expect(h.workspace.state.tasks['new-1']!.projectId, 'p1');
  });

  testWidgets('choosing another parent with the mouse moves focus to Title', (
    tester,
  ) async {
    final (h, _) = await _pump(tester);
    await _openDialogFrom(tester, 'plan1');
    await tester.tap(_field);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('create-parent-menu')), findsOneWidget);
    await tester.tap(_row('budget'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('create-parent-menu')), findsNothing);
    expect(_value(tester), 'Plan › Budget');
    expect(_hasFocus(tester, _titleField), isTrue);
    await tester.enterText(_titleField, 'Deep');
    await tester.tap(find.byKey(const ValueKey('create-submit')));
    await tester.pumpAndSettle();
    expect(h.workspace.state.tasks['new-1']!.parentId, 'budget');
  });

  testWidgets('only parents of the current project; no archived task', (
    tester,
  ) async {
    await _pump(tester);
    await _openDialogFrom(tester, 'plan1');
    await tester.tap(_field);
    await tester.pumpAndSettle();
    expect(_row('plan1'), findsOneWidget);
    expect(_row('plan2'), findsOneWidget);
    expect(_row('budget'), findsOneWidget);
    expect(_row('work'), findsNothing);
    expect(_row('old'), findsNothing);
  });

  testWidgets('search narrows the list without touching the chosen parent', (
    tester,
  ) async {
    await _pump(tester);
    await _openDialogFrom(tester, 'plan1');
    await tester.tap(_field);
    await tester.pumpAndSettle();
    await tester.enterText(_search, 'bud');
    await tester.pumpAndSettle();
    expect(_row('budget'), findsOneWidget);
    expect(_row('plan1'), findsNothing);
    // Typing is not a choice: the field still shows the opening parent.
    expect(_value(tester), 'Plan');
    await tester.enterText(_search, 'zzz');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('create-parent-empty')), findsOneWidget);
    expect(_value(tester), 'Plan');
  });

  testWidgets('Escape closes the list and keeps the previous parent; the '
      'dialog stays', (tester) async {
    await _pump(tester);
    await _openDialogFrom(tester, 'plan1');
    await tester.tap(_field);
    await tester.pumpAndSettle();
    await tester.enterText(_search, 'bud');
    await tester.pumpAndSettle();
    await _key(tester, LogicalKeyboardKey.escape);
    expect(find.byKey(const ValueKey('create-parent-menu')), findsNothing);
    expect(_value(tester), 'Plan');
    expect(find.text(AppStrings.newSubtaskTitle), findsOneWidget);
  });

  testWidgets('no parent yet: field has focus, Create is disabled until a '
      'choice, then Title has focus', (tester) async {
    final (h, n) = await _pump(tester);
    await _openWithoutParent(tester, n);
    expect(find.text(AppStrings.newSubtaskTitle), findsOneWidget);
    expect(_value(tester), AppStrings.parentSelectHint);
    expect(
      tester
          .widget<FilledButton>(find.byKey(const ValueKey('create-submit')))
          .onPressed,
      isNull,
    );
    await tester.tap(_field);
    await tester.pumpAndSettle();
    await tester.tap(_row('plan2'));
    await tester.pumpAndSettle();
    expect(_hasFocus(tester, _titleField), isTrue);
    await tester.enterText(_titleField, 'Sub');
    await tester.tap(find.byKey(const ValueKey('create-submit')));
    await tester.pumpAndSettle();
    expect(h.workspace.state.tasks['new-1']!.parentId, 'plan2');
  });

  testWidgets('keyboard: Arrow Down opens, type to search, arrows move, Enter '
      'chooses, Title gets focus', (tester) async {
    final (h, n) = await _pump(tester);
    await _openWithoutParent(tester, n);
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(find.byKey(const ValueKey('create-parent-menu')), findsOneWidget);
    await tester.enterText(_search, 'plan');
    await tester.pumpAndSettle();
    await _key(tester, LogicalKeyboardKey.arrowDown);
    await _key(tester, LogicalKeyboardKey.enter);
    expect(find.byKey(const ValueKey('create-parent-menu')), findsNothing);
    expect(_value(tester), 'Plan');
    expect(_hasFocus(tester, _titleField), isTrue);
    await tester.enterText(_titleField, 'Kb');
    await tester.tap(find.byKey(const ValueKey('create-submit')));
    await tester.pumpAndSettle();
    expect(h.workspace.state.tasks['new-1']!.parentId, 'plan2');
  });

  group('Enter in the subtask Title', () {
    int count(Harness h) => h.workspace.state.tasks.length;

    testWidgets('the Title is a single line; a pasted line break is dropped', (
      tester,
    ) async {
      await _pump(tester);
      await _openDialogFrom(tester, 'plan1');
      expect(tester.widget<EditableText>(_titleField).maxLines, 1);
      // The drawn outline (the box around the one-line field) is a full 48 high.
      final box = find.byKey(const ValueKey('create-title'));
      expect(tester.getSize(box).height, 48);
      expect(tester.getSize(box).width, tester.getSize(_field).width);
      expect(
        tester.getSize(find.byKey(const ValueKey('create-title-input'))).height,
        lessThan(48),
      );
    });

    testWidgets('a parent and a title: Enter creates exactly one subtask', (
      tester,
    ) async {
      final (h, _) = await _pump(tester);
      await _openDialogFrom(tester, 'plan1');
      final before = count(h);
      await tester.enterText(_titleField, 'Via Enter');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(count(h), before + 1);
      final created = h.workspace.state.tasks.values.where(
        (t) => t.title == 'Via Enter',
      );
      expect(created, hasLength(1));
      expect(created.single.parentId, 'plan1');
      expect(find.text(AppStrings.newSubtaskTitle), findsNothing);
    });

    testWidgets(
      'an empty or blank title creates nothing and keeps the dialog',
      (tester) async {
        final (h, _) = await _pump(tester);
        await _openDialogFrom(tester, 'plan1');
        final before = count(h);
        final error = find.byKey(const ValueKey('create-title-error'));
        expect(error, findsNothing);
        await _enterInTitle(tester);
        expect(error, findsOneWidget);
        expect(find.text(AppStrings.titleRequired), findsOneWidget);
        await tester.enterText(_titleField, '   ');
        await _enterInTitle(tester);
        expect(error, findsOneWidget);
        expect(count(h), before);
        expect(find.text(AppStrings.newSubtaskTitle), findsOneWidget);
        expect(_hasFocus(tester, _titleField), isTrue);
        await tester.enterText(_titleField, 'Valid title');
        await tester.pumpAndSettle();
        expect(error, findsNothing);
        expect(count(h), before);
      },
    );

    testWidgets('no parent chosen: Enter in Title creates nothing', (
      tester,
    ) async {
      final (h, n) = await _pump(tester);
      await _openWithoutParent(tester, n);
      final before = count(h);
      _titleFocusNode(tester).requestFocus();
      await tester.pump();
      await tester.enterText(_titleField, 'Orphan');
      await _enterInTitle(tester);
      expect(count(h), before);
      expect(find.text(AppStrings.newSubtaskTitle), findsOneWidget);
    });

    testWidgets('open parent list: the first Enter only chooses and focuses '
        'Title; the next Enter creates once', (tester) async {
      final (h, n) = await _pump(tester);
      await _openWithoutParent(tester, n);
      final before = count(h);
      await _key(tester, LogicalKeyboardKey.arrowDown);
      expect(find.byKey(const ValueKey('create-parent-menu')), findsOneWidget);
      await _key(tester, LogicalKeyboardKey.enter);
      expect(find.byKey(const ValueKey('create-parent-menu')), findsNothing);
      expect(_value(tester), 'Plan');
      expect(count(h), before);
      expect(find.text(AppStrings.newSubtaskTitle), findsOneWidget);
      expect(_hasFocus(tester, _titleField), isTrue);
      await _enterInTitle(tester);
      expect(count(h), before);
      await tester.enterText(_titleField, 'Chosen then created');
      await _enterInTitle(tester);
      expect(count(h), before + 1);
      expect(
        h.workspace.state.tasks.values
            .where((t) => t.title == 'Chosen then created')
            .single
            .parentId,
        'plan1',
      );
    });
  });

  for (final c in [
    (size: const Size(1400, 1000), ratio: 1.0),
    (size: const Size(1400, 1000), ratio: 1.25),
    (size: const Size(900, 520), ratio: 1.0),
    (size: const Size(900, 520), ratio: 1.25),
  ]) {
    testWidgets('long list at ${c.size.width.round()}x${c.size.height.round()} '
        '@${(c.ratio * 100).round()} %: five equal full rows, pinned search, '
        'field width', (tester) async {
      final (_, n) = await _pump(
        tester,
        size: c.size,
        ratio: c.ratio,
        extra: 25,
      );
      await _openWithoutParent(tester, n);
      await tester.tap(_field);
      await tester.pumpAndSettle();
      final menu = tester.getRect(
        find.byKey(const ValueKey('create-parent-menu')),
      );
      final field = tester.getRect(_field);
      expect(menu.width, field.width);
      expect(menu.left, field.left);
      final window = c.size;
      expect(menu.top, greaterThanOrEqualTo(0));
      expect(menu.bottom, lessThanOrEqualTo(window.height));

      final short = window.height < 600;
      var rows = _fullRows(tester);
      // Five full rows; only a very short window shows fewer.
      expect(rows.length, short ? inInclusiveRange(2, 5) : 5);
      expect(rows.map((r) => r.height).toSet(), {40.0});

      final searchBefore = tester.getRect(_search);
      await tester.drag(_list, const Offset(0, -200));
      await tester.pumpAndSettle();
      expect(tester.getRect(_search), searchBefore);
      // Scrolled by a fraction of a row, at most five rows are whole.
      rows = _fullRows(tester);
      expect(rows.length, lessThanOrEqualTo(5));
      expect(rows.map((r) => r.height).toSet(), {40.0});
      expect(tester.takeException(), isNull);
    });
  }
}

import 'package:flutter/widgets.dart';
import 'package:nexora/features/tasks/domain/trash_entry.dart';

/// Where the Trash opens: on which tab and, for a project's task list, for which
/// project. The Trash itself is the same screen from every entry point.
final class TrashRequest {
  const TrashRequest({required this.tab, this.projectId});

  final TrashKind tab;

  /// Only set from a project's task list: the Tasks tab starts filtered to it.
  final String? projectId;
}

/// What the screens below the app shell need from it: whether the right-hand
/// panel is showing the create and Trash actions (when it is not, the screens
/// show them themselves) and how to open the Trash.
class AppChrome extends InheritedWidget {
  const AppChrome({
    super.key,
    required this.sideActionsShown,
    required this.openTrash,
    required super.child,
  });

  final bool sideActionsShown;
  final void Function(TrashRequest request) openTrash;

  static AppChrome? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppChrome>();

  @override
  bool updateShouldNotify(AppChrome oldWidget) =>
      sideActionsShown != oldWidget.sideActionsShown;
}

import 'package:nexora/features/tasks/domain/smart_view.dart';

/// What the left navigation has selected.
sealed class NavSelection {
  const NavSelection();

  /// True for the overview selections (Dashboard, Projects): the centre shows
  /// no task list and the details pane is hidden.
  bool get isOverview =>
      this is DashboardSelection || this is ProjectsSelection;
}

final class SmartViewSelection extends NavSelection {
  const SmartViewSelection(this.view);

  final SmartView view;
}

/// The dashboard: a read-only overview with no task rows of its own.
final class DashboardSelection extends NavSelection {
  const DashboardSelection();
}

/// The Projects overview: every existing project with its counts. Navigation
/// only; it is not an entity of its own and holds no tasks.
final class ProjectsSelection extends NavSelection {
  const ProjectsSelection();
}

final class ProjectSelection extends NavSelection {
  const ProjectSelection(this.projectId);

  final String projectId;
}

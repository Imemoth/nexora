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

  @override
  bool operator ==(Object other) =>
      other is SmartViewSelection && other.view == view;

  @override
  int get hashCode => Object.hash(SmartViewSelection, view);
}

/// The dashboard: a read-only overview with no task rows of its own.
final class DashboardSelection extends NavSelection {
  const DashboardSelection();

  @override
  bool operator ==(Object other) => other is DashboardSelection;

  @override
  int get hashCode => (DashboardSelection).hashCode;
}

/// The Projects overview: every existing project with its counts. Navigation
/// only; it is not an entity of its own and holds no tasks.
final class ProjectsSelection extends NavSelection {
  const ProjectsSelection();

  @override
  bool operator ==(Object other) => other is ProjectsSelection;

  @override
  int get hashCode => (ProjectsSelection).hashCode;
}

final class ProjectSelection extends NavSelection {
  const ProjectSelection(this.projectId);

  final String projectId;

  @override
  bool operator ==(Object other) =>
      other is ProjectSelection && other.projectId == projectId;

  @override
  int get hashCode => Object.hash(ProjectSelection, projectId);
}

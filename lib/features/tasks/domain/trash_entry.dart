/// What kind of item sits in the Trash.
enum TrashKind { task, project }

/// One entry of the Trash: the root of one "move to Trash" action (ADR 0005).
///
/// A task entry stands for the task and its subtasks; a project entry for the
/// project and its tasks. Tasks that were moved to the Trash on their own
/// earlier are separate entries, not part of a later project entry.
final class TrashEntry {
  const TrashEntry({
    required this.kind,
    required this.id,
    required this.title,
    required this.batchId,
    required this.trashedAt,
    required this.taskCount,
    this.projectId,
    this.projectName,
    this.blockedBy,
  });

  final TrashKind kind;
  final String id;

  /// The task title or the project name.
  final String title;

  /// The action this entry was trashed in. Restoring brings back exactly it.
  final String batchId;
  final DateTime trashedAt;

  /// Tasks in the entry: the task and its subtasks, or the project's tasks.
  final int taskCount;

  /// For a task: the id of the project it belongs to (also when that project
  /// is itself in the Trash).
  final String? projectId;

  /// For a task: the name of the project it belongs to.
  final String? projectName;

  /// Set when the entry cannot be restored yet: the name of the project or
  /// parent task that must be restored first (or is gone for good).
  final String? blockedBy;

  bool get canRestore => blockedBy == null;
}

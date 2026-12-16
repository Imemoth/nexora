import 'package:nexora/features/tasks/domain/project.dart';
import 'package:nexora/features/tasks/domain/task.dart';
import 'package:nexora/features/tasks/domain/trash_entry.dart';

/// Async storage contract for projects and tasks.
///
/// Phase 2 replaces the in-memory implementation with SQLite without changing
/// the workspace or the UI.
abstract interface class TaskRepository {
  Future<List<Project>> loadProjects();

  Future<List<Task>> loadTasks();

  /// Inserts or replaces the task with the same id.
  ///
  /// Throws `RepositoryException` when the write cannot complete.
  Future<void> saveTask(Task task);
}

/// Optional capability: a repository that can delete a subtree or a whole
/// project in one transaction (soft delete; one operation for the whole
/// subtree, applied by the server completely or not at all).
abstract interface class TreeDeleter {
  /// Deletes [id] and every live descendant. Throws `RepositoryException`
  /// (and changes nothing) when it cannot.
  Future<void> softDeleteTaskTree(String id);

  /// Deletes the project and all its live tasks, like [softDeleteTaskTree].
  Future<void> softDeleteProjectTree(String id);
}

/// Optional capability: a repository that can store a new project. The workspace
/// offers "New project" only when its repository has it.
abstract interface class ProjectStore {
  Future<void> saveProject(Project project);
}

/// Optional capability: the recoverable Trash (ADR 0005). A trashed item is not
/// deleted: it keeps its id, parent and status and can be restored. Deleting for
/// good is [TreeDeleter] and is offered only for entries of the Trash.
abstract interface class TrashStore {
  /// Whether moving a synchronized item to the Trash is possible now. False while
  /// signed in to a server that does not support the Trash (the move would exist
  /// on this device only).
  bool get trashAvailable;

  /// Moves [id] and every live descendant to the Trash as one action. Returns
  /// the number of tasks moved. Throws `RepositoryException` (changing nothing)
  /// when it cannot.
  Future<int> trashTaskTree(String id);

  /// Moves the project and all its live tasks to the Trash as one action.
  Future<int> trashProjectTree(String id);

  /// The entries of the Trash, newest first.
  Future<List<TrashEntry>> loadTrash();

  /// Restores the whole action the entry was trashed in, with the same ids.
  /// Throws `RepositoryException` when its project or parent is still in the
  /// Trash (restore that first).
  Future<void> restoreTrashEntry(TrashKind kind, String id);
}

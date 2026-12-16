/// Stable error codes for the workspace. Presentation maps each code to text.
enum WorkspaceError {
  titleRequired,
  titleTooLong,
  unknownProject,
  unknownParent,
  parentArchived,
  saveFailed,
  loadFailed,

  /// A creation was requested while an unsaved-change decision is open.
  unsavedChangesPending,

  /// A delete could not complete; nothing was changed.
  deleteFailed,

  /// Moving to the Trash or restoring could not complete; nothing changed.
  trashFailed,

  /// The server of this account does not support the Trash yet.
  trashUnavailable,

  /// The last project cannot be deleted.
  lastProject,

  /// Another save, creation or gate decision is already running.
  operationInProgress,

  /// The task being edited was deleted by an incoming change. Save is refused
  /// (it would resurrect a deleted record); the edits stay until the user
  /// discards them.
  taskDeletedElsewhere,
}

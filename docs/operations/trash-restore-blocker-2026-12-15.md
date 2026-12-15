# Recoverable Trash (Lomtár): blocker record, 2026-12-15

Status: **blocked, not implemented.** No Trash entry, no Restore button and no Trash screen exist in the app. Projects overview and the Archived filter are implemented (commits on `feature/phase-5-ui-ux`). Register: `docs/coordination/status-register.md`.

## Why the current protocol cannot carry a restorable Trash

1. **Delete is a permanent tombstone by an approved decision.** D-T "Tombstones are permanent; no undelete" (`docs/architecture/decisions/0002-sync-protocol.md`, `docs/architecture/data-contract.md` row 5). The "tombstone revert block" is listed as **applied** to the hosted TEST database.
2. **The server enforces it.** `supabase/migrations/20261116100000_nexora_due_time.sql`, the update trigger: `if old.deleted_at is not null then if new.deleted_at is distinct from old.deleted_at then raise exception 'tombstones cannot be reverted'`. `recreate_copy` conflict resolution creates a new entity for the same reason.
3. **`softDeleteTaskTree` and `softDeleteProjectTree` send exactly that tombstone** (one atomic tree-delete operation, S3). Renaming the Delete button to "Move to Trash" would make a permanent, unrecoverable deletion look recoverable, and a Restore button could not work: the server refuses the undo and every other device has already applied the tombstone.
4. **The pushable field lists are fixed** (tasks: `parent_id, title, notes, status, priority, due_date, due_time, completed_at, sort_order, deleted_at`; projects: `name, description, color, is_archived, sort_order, deleted_at`). A synchronized "trashed" state, and the exact membership of one trash action, have no place in them.

## What a safe design needs (not built)

- A **separate** server state, for example `trashed_at` plus a `trash_batch_id`, that is not `deleted_at`. D-T stays true: Purge ("delete permanently") is the existing tombstone path.
- An **atomic RPC pair**, `trash_tree` and `restore_tree`, recording exact membership in one transaction (project, tasks and subtasks together, with their archived state), repeatable without duplicates, restoring the same ids and parent links, never restoring items trashed or deleted earlier on their own, and refusing a restore whose parent is still in the Trash.
- Changes to the apply, resolve and pull functions and the update trigger: edits or new children arriving from another device for a trashed tree must become a visible conflict or a restore preview, not a partial operation; an old or offline client that does not know `trashed_at` must not be able to edit or revive trashed or purged items (the server must reject it with a conflict).
- A new client schema version, outbox operation kinds, pull mapping, the Trash screen with counts before confirming, protection of unsaved edits and of the last active project.
- Tests on a disposable local database (the `supabase/tests` harness and the two-client e2e tests): the cases listed in the plan (child added or edited on the other device meanwhile; old client; repeat; no revival after purge).

## Why it is not done now

It needs a **new hosted migration** of the sync core and an amendment of the sync ADR. A hosted write needs the owner's separate, explicit approval of that exact operation (`CLAUDE.md` rule 5), and this task forbids touching the hosted database. A client-only (per-device) trash that defers the tombstone was considered and rejected: other devices would keep editing the item, a later Purge would collide with those edits, and the user would see an apparently working Restore that only works on one machine.

## Owner decisions needed

1. Approve the server-side design above (`trashed_at`, `trash_batch_id`, `trash_tree`/`restore_tree`) as a new sync slice, with an ADR amendment that keeps D-T for Purge.
2. Say how the REST API (`claude/nexora-rest-api-v1-3cfc45`) treats DELETE and restore; that branch is not touched here.
3. Approve a hosted migration only after the local and disposable-database tests pass.

## Update 2026-12-15 (later): server side built, client side NOT built

**Server:** the blocker's design is implemented as a local migration (`supabase/migrations/20261215100000_nexora_trash.sql`, ADR 0005) and verified on a disposable database. It is not applied to the hosted project.

**Client: not implemented yet, so the app still has no Trash and no Restore button** (nothing seemingly-working was added). What it needs, found by reading the code:
1. Local schema 7: `trashed_at`/`trash_batch_id` on `projects` and `tasks`; **rebuild `sync_outbox`** to widen `op_type` to include `trash` and `restore` (SQLite cannot alter a CHECK) and recreate its indexes and six triggers (`schema_v2.dart`).
2. `OutboxStore`: `recordTrashTree`/`recordRestore` patterned on `recordDeleteTree`; the claim step builds the base-version manifest for `trash` like for a tree delete; `_wireOperation` always sends the patch for the new types; acknowledgement and conflict handling (`outbox_store.dart` around lines 520-940) must handle `tree_trashed`/`tree_restored` and the `edit_deleted`/`parent_deleted`/`parent_has_live_children`/`delete_edited` conflicts of these ops (resolve = use server only).
3. `pull_applier.dart` and the snapshot digest: read the two new columns.
4. Repository capability (like `TreeDeleter`) plus workspace methods: trash with count preview, restore, purge (existing tombstone) only from the Trash with its own confirmation; trashed rows excluded from lists and counts; keep unsaved-edit and last-active-project protection.
5. Trash screen (Tasks/Projects tabs) opened from the top right of the Projects overview; "Delete" becomes "Move to Trash"; gated on the server's `features` containing `trash`.
6. Tests: SQLite, widget, goldens, and a two-client end-to-end test against a local database (`test/e2e/pg_harness.dart`).

## Update 2026-12-15 (final): client built

All six client items above are implemented and committed locally on `feature/phase-5-ui-ux` (not pushed). The Trash exists and works on one device without a server, and across devices once the server has the (still unapplied) migration; against a server without it, Move to Trash is refused with a message. Manual checks T1 to T6 are in `phase-5-acceptance.md`. Still open and needing the owner: the hosted migration, approval of ADR 0005, the old-server behaviour, and how the REST API treats DELETE/restore.

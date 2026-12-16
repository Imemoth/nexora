# ADR 0005: Recoverable Trash (a state separate from the permanent tombstone)

> **Policy:** Nexora is DEVELOPMENT/TEST only; no production exists; the Supabase project is DEV/TEST with mock data. Compatibility and rollback notes below are optional guidance, not production gates. Hosted writes still need the owner's separate, explicit approval of that exact operation.

Status: **server side implemented and tested on a disposable local database; NOT applied to the hosted project; client side see section 8.** Migration `supabase/migrations/20261215100000_nexora_trash.sql`, rollback `supabase/rollback/20261215100000_rollback_trash.sql`, suite `supabase/tests/trash_test.sql`.

## 1. Why
The permanent sync tombstone (ADR 0002 D-T) cannot be undone, so it cannot back a recoverable "Trash". `docs/operations/trash-restore-blocker-2026-12-15.md` records why Restore was not built on it. This ADR adds a **separate state** and leaves D-T, the `delete` operation and the REST `DELETE` meaning untouched.

## 2. Model
- `projects` and `tasks` get `trashed_at timestamptz` and `trash_batch_id uuid` (both set or both null, CHECK). They are tracked in `field_versions`/`change_seq` like any field and travel in pull rows unchanged (`to_jsonb(row)`), so no pull change is needed.
- A **batch** is one user action: "move task T (with its subtasks) to the Trash" or "move project P (with its tasks) to the Trash". The client picks the batch id.
- **Archived is unrelated.** `status = 'archived'` is never touched by trash or restore.
- **Purge** is the existing `delete` operation (tombstone, permanent). The client offers it only from the Trash, with its own confirmation. There is no automatic emptying.

## 3. Operations
| op | patch | effect |
|---|---|---|
| `trash` | `{"batch_id", "tree": [{"id","base_version"}...]}` | In one atomic step: the root and every live (not deleted, not trashed) descendant get `trashed_at = now()` and the batch id. Same verification as the tree delete: an unlisted live descendant added meanwhile -> `parent_has_live_children`; an edited root/member -> `delete_edited`; nothing is applied on a conflict. Root deleted or trashed in another batch -> `edit_deleted`. Same batch again -> idempotent `applied`. Result field `tree_trashed`. |
| `restore` | `{"batch_id"}` | Clears `trashed_at`/`trash_batch_id` on exactly the rows of that batch that are still trashed and not deleted (**same ids, parents and archived state**). Rows trashed earlier on their own (another batch) stay in the Trash. A task whose project or parent task is still trashed/deleted -> `parent_deleted` (restore the parent first). Root deleted -> `edit_deleted`. Not trashed any more -> idempotent `applied`. A tombstone is never undone. Result field `tree_restored`. |

Both are recorded in `sync_operations` (replay by `operation_id`, `operation_id_reuse` on a different body). `register_device` advertises `features: ["due_time","trash"]`.

Conflict resolution: trash/restore conflicts allow only `resolved_server`; `resolved_client`, `resolved_merged` and `recreate_copy` are `strategy_not_allowed`, so a purged entry can never be revived by "recreate" (the user re-issues the action instead).

## 4. Behaviour of other clients (tested in `trash_test.sql`)
| Actor | What happens |
|---|---|
| Old client edits a trashed task/project | `update` -> conflict `edit_deleted`, server value `{trashed_at, trash_batch_id}`. Visible, never a silent edit or revival. |
| Old client creates a task under a trashed project/parent | `parent_invalid`. |
| Old client moves a task under a trashed parent | `parent_invalid`. |
| Old client deletes (purges) a trashed entity | Works with a current base version (purge = tombstone); a stale base gives the usual `delete_edited`. |
| Old client pulls | Reads the known columns, ignores `trashed_at`/`trash_batch_id`, so trashed items **look live** on it until it is updated. Its edits are refused as above. This is the one visible compatibility gap. |
| Second (new) client | Pulls `trashed_at`/`trash_batch_id` and shows the items in its Trash; a trash/restore from either side converges through the batch id. |
| New client, old server (no `trash` feature) | Proposed (same precedent as `due_time`): the client keeps "Move to Trash" switched off while signed in to a server that does not advertise `trash`, and says so. **Decision requested**, see section 7. |
| REST `DELETE` | Unchanged: it is the tombstone, exactly as before. Restore is not offered over REST. |

## 5. Invariants kept
Per-user advisory lock, atomic apply, field versions, `change_seq`, ownership checks (`not_found` for a foreign entity), RLS and revoked direct writes (a direct `UPDATE` of the trash columns is denied), tombstones permanent.

## 6. Verified locally (PostgreSQL 18 on a disposable cluster)
All SQL suites (`supabase/tests/run_local.sh`), the new suite (69 assertions), the rollback proof (`verify_rollbacks.sh`: catalog restored exactly; the rollback refuses while Trash data exists) and the mutation checks (`mutation_checks.sh`, ten Trash-specific mutations, all caught; one further candidate was equivalent and dropped).

## 7. Decisions the owner must take (nothing was applied)
1. Approve this protocol amendment (new op types `trash`/`restore`, new columns, `features: trash`). It widens the CHECK on `sync_operations.op_type` and replaces `guard_row`, `check_parent`, `apply_operation`, `apply_core`, `resolve_core` and `register_device`.
2. Approve **applying the migration to the hosted DEV/TEST project** (a hosted write). The hosted project also still lacks the due-time migration (ADR 0004); the two files are independent and ordered by timestamp.
3. Confirm the old-server behaviour: "Move to Trash" disabled while signed in to a server without the `trash` feature (proposed), versus a local-only Trash that does not sync (rejected: it would diverge between machines).
4. REST API (`claude/nexora-rest-api-v1-3cfc45`): keep `DELETE` as the tombstone (unchanged, recommended) and treat trash/restore as client-only operations for now; adding REST verbs is a separate decision.

## 8. Client status
Implemented on `feature/phase-5-ui-ux` (local commits, not pushed):
- Local schema 7 (`trashed_at`/`trash_batch_id` on both tables; `sync_outbox` rebuilt for the `trash`/`restore` op types).
- Outbox records one `trash` op for the root with the whole tree manifest and a `restore` op with the batch id; refused ops put the local state back to the server's.
- The pull applier carries both columns. Trashed rows are excluded from every list and count and from reminders.
- The workspace and UI: Delete became Move to Trash (same guards: unsaved edits, last active project); a Trash screen (Tasks and Projects tabs) from the Projects overview; Restore (disabled with the reason when the parent is still trashed); Delete for good only there, after its own confirmation, through the existing tombstone path. Nothing empties the Trash automatically.
- Moving to the Trash is refused with a message while the signed-in server does not list the `trash` feature (a per-device trash that does not sync was rejected).
- Conflicts of these ops accept only the server state.
Tested: SQLite unit tests, widget tests, and `test/e2e/trash_sync_test.dart` against a disposable local PostgreSQL 18 (trash/restore across two clients with the same ids, project restore, earlier separate trash stays, a child added elsewhere becomes a visible conflict, purge is permanent, an old client's edit is refused and cannot revive, a server without the feature refuses). See `docs/coordination/status-register.md`.

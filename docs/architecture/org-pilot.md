# Organisation pilot: schema, server rules and tests

Status: **local/CI only. Not applied to any hosted project, not deployed, no UI.** Migration
`supabase/migrations/20261216200000_nexora_org_pilot.sql`. Owner authorization (2026-12-16): steps 1-4 of the pilot plan
(migration, SQL/RPC, SQL and HTTP tests) on disposable local and CI databases only; no hosted migration, deploy or merge.
The decision document with the reasoning (Hungarian) is the Claude Doc linked from the thread; this file records what the
code does.

## Boundary

* Separate schema `nexora_org`. The personal model (`public.projects`, `public.tasks`, `public.project_members`, the sync
  functions, the REST API v1 in `nexora_rest`) is not changed and does not reference `nexora_org` (asserted by test P2).
* No table privileges for `anon`, `authenticated`, `service_role` or `nexora_api`; RLS enabled with no policies. The only
  client path is 20 `public.nexora_org_*` wrappers (security invoker, `search_path = ''`, EXECUTE for `authenticated`
  only) over `security definer` entry points in `nexora_org`.
* `nexora_org.create_org` and `nexora_org.purge_write_results` are operator-only (no client grant).

## Authorization (one rule)

`project_role(user, project)` = the user's direct grant on the project (`viewer` | `editor`) **if** the user is an
**active** member of the project's organisation; otherwise null. There is no admin bypass and no group yet.

* No right: every read and write answers `NXG01 not_found`, identical to a non-existent id.
* Assignment: the caller must be an editor; the assignee must be an active member **and** an editor of the project
  (`NXG03`, the same answer whatever the reason). Assignment never grants access.
* Revocation: the grant row is deleted; assignments stay and are returned with `assignee_has_access = false`;
  "Assigned to me" is always assignments intersected with current access.
* Admin (`org_members.role = 'admin'`): manages members, projects and grants. Admin views return a project's neutral
  name, archived flag, version, creation time and the grantees only: no task count, no activity, no content
  (`admin_projects` key set is asserted exactly). Content needs a project grant like anybody else's. An admin may grant
  itself a right without a second approver; it is audited as `grant.self` / `grant.update.self` / `revoke.self`.
* Audit (`nexora_org.audit`): append-only, enforced by a trigger that also blocks the table owner (`NXG09`).

## Writes

Order inside every write: request-id check, locks, role (read after the locks), replay, role/archived checks,
version check (`FOR UPDATE`), apply, store result, audit. All in one transaction.

* **Serialisation with revocation.** Writes take the organisation lock shared and the project lock exclusive; grant and
  revoke take the same project lock; member suspension and role changes take the organisation lock exclusive. The role is
  read after the locks, so a write either commits before a concurrent revocation or is refused after it, never after it.
  Proven by `supabase/tests/concurrency/org_pilot_concurrency.sh`, whose negative control (locks replaced by no-ops)
  reproduces a write committing after the revoke returned.
* **Stale write.** Every write carries `base_version`. A mismatch is `NXG04 stale_version` with the current row as JSON
  in the error DETAIL (PostgREST `details`); nothing is written and nothing is merged. The client reloads and retries.
* **Idempotency.** `request_id` must be a client UUIDv7 whose timestamp is within `[now - 24 h, now + 5 min]`
  (`NXG06 request_expired`, `NXG07` for a non-v7 or null id). The result is stored in `write_results`
  `(user_id, request_id)` in the same transaction as the write. A repeat with the same body returns the stored result,
  **but only after the current access check passes**: after revocation the repeat gets `NXG01`, not the stored answer.
  A repeat with a different body is `NXG05`.
* **Purge.** `purge_write_results()` deletes stored results older than 25 h. A stored row's `created_at` is at most 5
  minutes before its id's timestamp, so by the time a row can be purged its id is already older than 24 h and every retry
  is refused as `NXG06` before anything executes: a late retry can never start as a new write (tests I7, HTTP I6/I7).

## Client contract (for whichever UI wins D2)

* An open view keeps its rows only while the server confirms access. The first successful permission check (any read or
  write of that project) that answers `NXG01` empties the view. A network failure is not a check: rows stay, marked stale.
* A save whose answer never arrived is **unknown**: shown neither as saved nor as failed; the client retries with the same
  `request_id` and shows the outcome of that retry.

## Error codes

| SQLSTATE | message | meaning |
|---|---|---|
| NXG01 | not_found | no such object, or no access (indistinguishable) |
| NXG02 | insufficient_role | viewer tried to write, or member tried an admin action |
| NXG03 | assignee_not_eligible | assignee is not an active editor of the project |
| NXG04 | stale_version | base_version is not current; DETAIL = current row |
| NXG05 | request_id_reuse | same request_id, different call or body |
| NXG06 | request_expired | request_id timestamp outside the 24 h window |
| NXG07 | invalid_request | bad input or request_id format |
| NXG08 | last_admin | the last active admin cannot be demoted or suspended |
| NXG09 | audit_immutable | audit rows cannot be changed or deleted |
| NXG10 | project_archived | archived project is read-only |

## Tests

| Layer | File | Runs in |
|---|---|---|
| L1 SQL (132 assertions: privileges, keys, access, assignment, status, conflict, idempotency, expiry and purge, admin visibility, self-grant, cross-organisation isolation, revocation, personal-sync isolation) | `supabase/tests/org_pilot_test.sql` | `run_local.sh` (local PostgreSQL; CI `supabase-schema-tests`, PostgreSQL 17) |
| L1c multi-session (revoke x write in both orders, suspension x write, stale race, negative control) | `supabase/tests/concurrency/org_pilot_concurrency.sh` | local; CI `supabase-schema-tests` |
| L2 HTTP (real JWTs, PostgREST, response-dropping proxy, open-view contract, late retry after purge) | `supabase/tests/http/org_pilot_http.test.mjs` | CI `org-pilot-http` (disposable Supabase stack, GoTrue sign-ups); locally against a PostgREST binary with locally minted tokens |

The personal ACL matrix in `supabase/tests/s2_auth_grants_test.sql` leaves the `nexora_org_*` wrappers to the exact
ACL check `S1_execute_acl_exact` in the organisation suite.

## Web client (local/CI only)

`org-web/` is the minimal web client chosen for the pilot (TypeScript, native HTML controls; owner decision D2,
2026-12-16): "Nekem kiosztva", "Projekt feladatai" (assignment) and "Projektjogok" (admin). Every change goes out only
with an explicit save button; arrow keys in a select send nothing. Run instructions, the browser walk-through test and
the manual NVDA checklist: `org-web/README.md`; CI: `.github/workflows/org-web-e2e.yml` (real Supabase Auth, two test
accounts). Not hosted anywhere.

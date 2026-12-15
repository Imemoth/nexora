# Nexora REST API v1 – reads and writes

Status: **DEV/TEST only, local/CI only, nothing deployed.** Round 1: `GET`, `HEAD`, `OPTIONS`. Round 2: `POST`, `PUT`, `PATCH`,
`DELETE` on `/v1/projects`, `/v1/projects/{id}`, `/v1/tasks`, `/v1/tasks/{id}` per
[`docs/api/rest-v1/`](../docs/api/rest-v1/Nexora-REST-API-v1-terv.md) and the
[OpenAPI contract](../docs/api/rest-v1/Nexora-REST-API-v1.openapi.json): transactional `Idempotency-Key` on `POST`, strong-ETag
`If-Match` on `PUT`/`PATCH`/`DELETE`, scopes `*:write` (needs `*:read` too) and `*:delete`, logical deletes (tombstones).
Allowed methods per route: collection `GET, HEAD, POST, OPTIONS`; item `GET, HEAD, PUT, PATCH, DELETE, OPTIONS`; anything else `405`.

## Layout

| Path | What |
|---|---|
| `src/handler.ts` | the whole HTTP behaviour as `Request -> Response` (routing, auth, scopes, rate limits, CORS, ETag, HEAD, write preconditions and body rules) |
| `src/db.ts`, `src/queries.ts` | reads: read-only, per-request identity (`nexora_api` -> `SET LOCAL ROLE authenticated` + claims, RLS) and the SQL |
| `src/writes.ts`, `src/validate.ts` | writes: one call to one definer function per request in one transaction; strict body validation (422 field list) |
| `src/{params,cursor,jwt,token,limiter,problem,config}.ts` | strict query parsing, signed keyset cursors, HS256 user JWT, `nxr_` tokens, limiter, RFC 9457 errors, env config |
| `src/node-server.ts` | loopback Node adapter (`npm run serve`); streams write bodies, the handler caps them at 64 KiB |
| `../supabase/migrations/20261213100000_nexora_api_tokens.sql` | `nexora_api` role + `nexora_rest.tokens` (digest only) + definer lookup |
| `../supabase/migrations/20261213110000_nexora_api_writes.sql` | `nexora_rest.idempotency` + the six definer write functions (`project_/task_` `create/update/delete`), executable only by `nexora_api` |
| `test/` | contract, unit and integration tests; `tools/demo-server.ts`; `examples/` curl + Postman |

## Tests

```powershell
cd api; npm ci; npm run typecheck; npm test      # needs a LOCAL PostgreSQL: PGHOST/PGPORT/PGUSER (+PGPASSWORD)
```

The integration tests create a throw-away database from the repository migrations, seed synthetic accounts/projects/tasks
and tokens, and drop it afterwards. They refuse a non-local `PGHOST`.
The PostgreSQL cluster must use a UTF-8 locale that knows Unicode case mapping (ICU or `en_US.utf8`, like the CI image and hosted Supabase): the `q` filters use `lower()`, so on a `--locale=C` cluster the Hungarian case-insensitivity tests (`ELSŐ` vs `Első`) fail. This is an environment prerequisite, not an API defect. DB-level boundary tests:
`supabase/tests/api_tokens_test.sql` and `supabase/tests/api_writes_test.sql` (run with `supabase/tests/run_local.sh`).

## How a write is made safe

* The runtime role has **no table write privilege**. Each write is one `SELECT nexora_rest.<op>(...)` of a `SECURITY DEFINER` function that only
  `nexora_api` may execute. The caller's identity is never a parameter: it is `request.jwt.claims.sub`, set from the verified token for that
  one transaction; the function derives the owner with `nexora_private.sync_user()` (anonymous/unknown users are refused) and then takes the
  **per-owner advisory lock** the desktop sync uses, so an API write and a desktop push never interleave.
* The `If-Match` tag is compared with the row's current `version` **inside** that transaction, after the lock; the hierarchy check
  (parent live / same project / not archived / no cycle), the due date+time pairing, `completed_at`, the last-project and not-empty rules run there too.
* Writes go through the existing guard triggers: `version`, `field_versions`, `change_seq` and permanent tombstones are stamped exactly as for a
  desktop change, so `nexora_sync_pull` delivers API writes and deletions to the app.
* `POST` idempotency: `nexora_rest.idempotency` is keyed by (owner, integration/client id, route, key) and stores a SHA-256 of the *normalised* validated input
  plus the original response. Reservation, write and stored response are one transaction (no "created but key not saved" gap); a replay returns the
  original body with `Idempotency-Replayed: true`; other content under the same key is `409 idempotency_conflict`; keys expire after 7 days.

## Try it by hand (synthetic data, local database)

```powershell
$env:PGHOST='localhost'; $env:PGPORT='54329'; $env:PGUSER='postgres'
node tools/demo-server.ts .local/demo.json 8787      # prints nothing secret; writes synthetic tokens to .local/demo.json (gitignored)
bash examples/curl-smoke.sh .local/demo.json
```

Postman: import `examples/nexora-rest-v1.postman_collection.json`, set the collection variables from `.local/demo.json`
(`baseUrl`, `token`, `tokenTasksOnly`, `tokenOther`, `tokenAllowlist`, `tokenRw`, `tokenAll`, `projectId`, `otherProjectId`, `taskId`, `origin`).
The "Writes" folder is self-contained (creates its own synthetic project/task and deletes them again).
`node examples/make-postman.mjs` regenerates the collection. Never put a real token in a shared collection.

## Configuration (production-shaped hosting is NOT set up; nothing here is deployed)

`NEXORA_API_DATABASE_URL` (role `nexora_api`), `NEXORA_API_CURSOR_SECRET`, `NEXORA_API_LOG_SECRET` (>= 32 chars each),
optional `NEXORA_API_JWT_SECRET` + `NEXORA_API_JWT_ISSUER` (Supabase HS256 user JWTs; without them JWTs are refused),
`NEXORA_API_ALLOWED_ORIGINS` (exact origins, never `*`), `NEXORA_API_HOST` (default `127.0.0.1`), `NEXORA_API_PORT`,
and the limits (`NEXORA_API_*_PER_*_PER_MIN`, including `NEXORA_API_WRITES_PER_CLIENT_PER_MIN` = 30 and `NEXORA_API_WRITES_PER_OWNER_PER_MIN` = 60;
`NEXORA_API_STATEMENT_TIMEOUT_MS` also bounds lock waits of a write). Secrets are never defaulted or printed.

## Decisions taken in this round where the contract is silent (please confirm)

* Unknown/duplicate query parameters on list endpoints: `422 validation_failed`; any query parameter on a detail endpoint:
  `400 invalid_request` (the contract documents no 422 there). Malformed path id: `400 invalid_id`.
* A `GET`/`HEAD` that carries a body (`Content-Length` > 0 or `Transfer-Encoding`) is `400`.
* A method a route does not offer is `405` with that route's own `Allow` (also in `OPTIONS` and `Access-Control-Allow-Methods`).
* Archived *projects* (`is_archived`) are listed (the contract has no such field); archived *tasks* only with `status=archived`.
* `sort_order` is a `numeric` in the database and an integer in the contract: floored and clamped to 0..2147483647.
* Timestamps are microsecond-precise RFC 3339 UTC with trailing zeros trimmed; `due_time` is `HH:MM`.
* No `304`/`If-None-Match` (not in the contract). `ETag` is `"<kind>-v1-<server version>"`.
* Rate limits are per process (in memory); a multi-instance deployment needs a shared limiter.
* Contract nits: `operationId` casing is inconsistent (`listprojects`, `listtasks` vs camelCase); 405/route-404 are not documented.

## Decisions taken in round 2 where the contract is silent (owner-confirmed items are marked)

* **Open desktop sync conflict** (confirmed): `409 blocked_by_conflict` applies only when *that very resource* already has an open `sync_conflicts` row; a conflict on a sibling, the parent project or a child never blocks. A stale `If-Match` stays `412 stale_version`, and the API never creates a conflict record (blocked or stale writes change nothing).
* **Unusable parent** (unknown, other account, other project, deleted, archived, itself, a cycle) is one uniform `422` with
  `errors[{field:"parent_id", code:"invalid_reference"}]`; no detail tells which case it was. A `project_id` that is unknown/foreign/outside the
  token's allow-list is `404` (POST; confirmed), as is any hidden resource.
* **Validation codes** in `errors[]`: `required`, `invalid_type`, `invalid_value`, `too_short`, `too_long`, `null_not_allowed`, `unknown_field`,
  `read_only` (server-owned or immutable fields such as `id`, `version`, `completed_at`, and `project_id` on PUT/PATCH), `empty_patch`
  (field `$`), `requires_due_date`, `invalid_reference`, `out_of_range`. A body that is not a JSON object: `422` with field `$`.
* **Error codes** not named by the contract: `invalid_idempotency_key` (400), `invalid_precondition` (400), `precondition_required` (428),
  `stale_version` (412), `payload_too_large` (413), `unsupported_media_type` (415), `idempotency_conflict` / `resource_not_empty` / `last_project` /
  `blocked_by_conflict` (409). Missing `Idempotency-Key` is `400 invalid_idempotency_key`.
* `If-Match` must be exactly one quoted `"<kind>-v1-<n>"`; `*`, `W/`, lists and unsupported formats are `400`; a well-formed tag of the wrong kind or an old
  version is `412`. The body is read only after the precondition headers pass; `DELETE` takes neither a body nor a query (`400`).
* **PUT answers 200 without an `ETag` header** (confirmed; the contract lists none for PUT); the new tag is fetched with `GET`/`HEAD`. PATCH and POST do carry it. `PUT` is implemented as a patch of every
  field in the same transaction, so a replace that changes nothing does not bump the version.
* **Content type**: `application/json` (optional `charset=utf-8`), anything else `415`. A UTF-8 BOM, invalid UTF-8 and empty bodies are `400`.
* A write token needs the matching **read** scope as well (the response is the full object); a `DELETE` needs only `*:delete`. A token with a project
  allow-list cannot create projects (`403 insufficient_scope`); it can write tasks inside its projects.
* Task `sort_order` default is the next free place among the **live siblings** (same parent); project default is after the last live project.
* Write rate limits (30 per client, 60 per account per minute by default; confirmed for DEV/TEST) are separate from the read limits and per process, like those.
* All error codes, including the round-2 ones, are enumerated in the OpenAPI document (`components.schemas.ProblemCode`, `FieldErrorCode`, and `x-nexora-codes` on every problem response); the integration tests validate real responses against that enum.
* Replay of an idempotent POST is checked against the caller's *current* allow-list and the resource's *current* existence (deleted -> `404`, never recreated).
* API writes never create a desktop conflict record: a stale tag is `412` and the app's data is untouched.


# Nexora REST API v1 – first round (read)

Status: **DEV/TEST only.** Round 1 implements `GET`, `HEAD` and `OPTIONS` on `/v1/projects`, `/v1/projects/{id}`,
`/v1/tasks`, `/v1/tasks/{id}` per [`docs/api/rest-v1/`](../docs/api/rest-v1/Nexora-REST-API-v1-terv.md) and the
[OpenAPI contract](../docs/api/rest-v1/Nexora-REST-API-v1.openapi.json). `POST`/`PUT`/`PATCH`/`DELETE` answer `405`
(with `Allow: GET, HEAD, OPTIONS`) until the transactional-idempotency and `If-Match` round lands.

## Layout

| Path | What |
|---|---|
| `src/handler.ts` | the whole HTTP behaviour as `Request -> Response` (routing, auth, scopes, rate limits, CORS, ETag, HEAD) |
| `src/db.ts`, `src/queries.ts` | read-only, per-request identity (`nexora_api` -> `SET LOCAL ROLE authenticated` + claims, RLS) and the SQL |
| `src/{params,cursor,jwt,token,limiter,problem,config}.ts` | strict query parsing, signed keyset cursors, HS256 user JWT, `nxr_` tokens, limiter, RFC 9457 errors, env config |
| `src/node-server.ts` | loopback Node adapter (`npm run serve`) |
| `../supabase/migrations/20261213100000_nexora_api_tokens.sql` | `nexora_api` role + `nexora_rest.tokens` (digest only) + definer lookup |
| `test/` | contract, unit and integration tests; `tools/demo-server.ts`; `examples/` curl + Postman |

## Tests

```powershell
cd api; npm ci; npm run typecheck; npm test      # needs a LOCAL PostgreSQL: PGHOST/PGPORT/PGUSER (+PGPASSWORD)
```

The integration tests create a throw-away database from the repository migrations, seed synthetic accounts/projects/tasks
and tokens, and drop it afterwards. They refuse a non-local `PGHOST`. DB-level boundary tests:
`supabase/tests/api_tokens_test.sql` (runs with `supabase/tests/run_local.sh`).

## Try it by hand (synthetic data, local database)

```powershell
$env:PGHOST='localhost'; $env:PGPORT='54329'; $env:PGUSER='postgres'
node tools/demo-server.ts .local/demo.json 8787      # prints nothing secret; writes synthetic tokens to .local/demo.json (gitignored)
bash examples/curl-smoke.sh .local/demo.json
```

Postman: import `examples/nexora-rest-v1.postman_collection.json`, set the collection variables from `.local/demo.json`
(`baseUrl`, `token`, `tokenTasksOnly`, `tokenOther`, `tokenAllowlist`, `projectId`, `otherProjectId`, `taskId`, `origin`).
`node examples/make-postman.mjs` regenerates the collection. Never put a real token in a shared collection.

## Configuration (production-shaped hosting is NOT set up; nothing here is deployed)

`NEXORA_API_DATABASE_URL` (role `nexora_api`), `NEXORA_API_CURSOR_SECRET`, `NEXORA_API_LOG_SECRET` (>= 32 chars each),
optional `NEXORA_API_JWT_SECRET` + `NEXORA_API_JWT_ISSUER` (Supabase HS256 user JWTs; without them JWTs are refused),
`NEXORA_API_ALLOWED_ORIGINS` (exact origins, never `*`), `NEXORA_API_HOST` (default `127.0.0.1`), `NEXORA_API_PORT`,
and the limits (`NEXORA_API_*_PER_*_PER_MIN`, `NEXORA_API_STATEMENT_TIMEOUT_MS`). Secrets are never defaulted or printed.

## Decisions taken in this round where the contract is silent (please confirm)

* Unknown/duplicate query parameters on list endpoints: `422 validation_failed`; any query parameter on a detail endpoint:
  `400 invalid_request` (the contract documents no 422 there). Malformed path id: `400 invalid_id`.
* A `GET`/`HEAD` that carries a body (`Content-Length` > 0 or `Transfer-Encoding`) is `400`.
* Unimplemented write methods on known routes: `405` with `Allow` listing only what exists now.
* Archived *projects* (`is_archived`) are listed (the contract has no such field); archived *tasks* only with `status=archived`.
* `sort_order` is a `numeric` in the database and an integer in the contract: floored and clamped to 0..2147483647.
* Timestamps are microsecond-precise RFC 3339 UTC with trailing zeros trimmed; `due_time` is `HH:MM`.
* No `304`/`If-None-Match` (not in the contract). `ETag` is `"<kind>-v1-<server version>"`.
* Rate limits are per process (in memory); a multi-instance deployment needs a shared limiter.
* Contract nits: `operationId` casing is inconsistent (`listprojects`, `listtasks` vs camelCase); the `OPTIONS` `Allow` example shows the
  full future method set while round 1 returns `GET, HEAD, OPTIONS`; 405/route-404 are not documented.

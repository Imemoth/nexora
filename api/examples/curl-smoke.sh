#!/usr/bin/env bash
# curl smoke test of REST API v1 (reads and writes) against a locally running demo server (tools/demo-server.ts).
#   bash examples/curl-smoke.sh <fixture.json>
# Reads base URL, ids and the SYNTHETIC tokens from the fixture file. Exits non-zero on the first failed expectation.
set -u
FIX="${1:?usage: curl-smoke.sh <fixture.json>}"
j() { node -e "const f=JSON.parse(require('fs').readFileSync(process.argv[1],'utf8'));const v=process.argv[2].split('.').reduce((o,k)=>o[k],f);process.stdout.write(String(v))" "$FIX" "$1"; }
BASE=$(j baseUrl); FULL=$(j tokens.full); RW=$(j tokens.rw); ALL=$(j tokens.all); TASKS=$(j tokens.tasksOnly); OTHER=$(j tokens.otherAccount); ALLOW=$(j tokens.allowlist)
P1=$(j ids.pA1); T1=$(j ids.t1); TB=$(j ids.tB1); ORIGIN=$(j origin)
fail=0
expect() { # name, want-status, curl args...
  local name="$1" want="$2"; shift 2
  local got; got=$(curl -s -o /tmp/nx-body.$$ -w '%{http_code}' "$@")
  if [ "$got" = "$want" ]; then echo "ok   $got  $name"; else echo "FAIL $got (want $want)  $name"; head -c 300 /tmp/nx-body.$$; echo; fail=1; fi
}
bodyhas() { grep -q "$1" /tmp/nx-body.$$ && echo "ok        body contains: $1" || { echo "FAIL      body lacks: $1"; fail=1; }; }
bodylacks() { grep -q "$1" /tmp/nx-body.$$ && { echo "FAIL      body leaks: $1"; fail=1; } || echo "ok        body free of: $1"; }
H=(-H "Authorization: Bearer $FULL")

expect "GET projects" 200 "${H[@]}" "$BASE/v1/projects";                          bodyhas '"next_cursor":null'
expect "GET projects?limit=2 (paged)" 200 "${H[@]}" "$BASE/v1/projects?limit=2";   bodyhas '"next_cursor":"'
expect "GET projects?q=pr%C3%B3ba (case-insens. Hungarian)" 200 "${H[@]}" "$BASE/v1/projects?q=PR%C3%93BA"; bodyhas 'Próbaprojekt'
expect "GET project detail" 200 "${H[@]}" -D /tmp/nx-hdr.$$ "$BASE/v1/projects/$P1"; grep -qi '^etag: "project-v1-1"' /tmp/nx-hdr.$$ && echo "ok        ETag \"project-v1-1\"" || { echo "FAIL      ETag"; fail=1; }
expect "GET tasks?status=done" 200 "${H[@]}" "$BASE/v1/tasks?status=done";         bodylacks '"notes"'
expect "GET task detail has notes + ETag" 200 "${H[@]}" -D /tmp/nx-hdr.$$ "$BASE/v1/tasks/$T1"; bodyhas 'titkos jegyzet'; grep -qi '^etag: "task-v1-1"' /tmp/nx-hdr.$$ && echo "ok        ETag \"task-v1-1\"" || { echo "FAIL      ETag"; fail=1; }
expect "GET tasks?due_from..due_to" 200 "${H[@]}" "$BASE/v1/tasks?due_from=2027-01-15&due_to=2027-01-19"; bodyhas "$T1"
expect "HEAD task detail (no body)" 200 "${H[@]}" -I "$BASE/v1/tasks/$T1"
expect "HEAD without token (401, no body)" 401 -I "$BASE/v1/tasks"
expect "OPTIONS needs no token" 204 -X OPTIONS "$BASE/v1/tasks"
expect "OPTIONS approved origin" 204 -X OPTIONS -H "Origin: $ORIGIN" -H "Access-Control-Request-Method: GET" "$BASE/v1/tasks"
expect "OPTIONS foreign origin refused" 403 -X OPTIONS -H "Origin: http://evil.example" "$BASE/v1/tasks"
expect "no token" 401 "$BASE/v1/tasks"
expect "tasks:read token cannot read projects" 403 -H "Authorization: Bearer $TASKS" "$BASE/v1/projects"
expect "other account: own data only" 200 -H "Authorization: Bearer $OTHER" "$BASE/v1/tasks";  bodylacks "$T1"; bodyhas "$TB"
expect "other account: A's task is 404" 404 -H "Authorization: Bearer $OTHER" "$BASE/v1/tasks/$T1"
expect "allow-listed token: other project is 404" 404 -H "Authorization: Bearer $ALLOW" "$BASE/v1/projects/$(j ids.pA2)"
expect "bad filter is 422" 422 "${H[@]}" "$BASE/v1/tasks?status=bogus"; bodyhas 'validation_failed'
expect "bad cursor is 400" 400 "${H[@]}" "$BASE/v1/tasks?cursor=garbage"; bodyhas 'invalid_cursor'
expect "PATCH on a collection is 405 with that route's Allow" 405 "${H[@]}" -X PATCH "$BASE/v1/tasks"

# ---- writes: a full lifecycle with a read+write token (RW) and an everything token (ALL); synthetic data only
JSON=(-H "Content-Type: application/json")
KEY="smoke-$$-$(date +%s)"
W=(-H "Authorization: Bearer $RW"); A=(-H "Authorization: Bearer $ALL")
expect "POST project without Idempotency-Key (400)" 400 "${W[@]}" "${JSON[@]}" -X POST -d '{"name":"smoke"}' "$BASE/v1/projects"; bodyhas 'invalid_idempotency_key'
expect "POST project with a read-only token (403)" 403 "${H[@]}" "${JSON[@]}" -H "Idempotency-Key: $KEY-x" -X POST -d '{"name":"smoke"}' "$BASE/v1/projects"
expect "POST project (201)" 201 "${W[@]}" "${JSON[@]}" -H "Idempotency-Key: $KEY-p" -X POST -d '{"name":"Smoke projekt"}' -D /tmp/nx-hdr.$$ "$BASE/v1/projects"
PID=$(sed -n 's/^{"id":"\([^"]*\)".*/\1/p' /tmp/nx-body.$$)
grep -qi "^location: /v1/projects/$PID" /tmp/nx-hdr.$$ && echo "ok        Location header" || { echo "FAIL      Location"; fail=1; }
expect "POST project replay (201, Idempotency-Replayed)" 201 "${W[@]}" "${JSON[@]}" -H "Idempotency-Key: $KEY-p" -X POST -d '{"name":"Smoke projekt"}' -D /tmp/nx-hdr.$$ "$BASE/v1/projects"; bodyhas "$PID"
grep -qi '^idempotency-replayed: true' /tmp/nx-hdr.$$ && echo "ok        Idempotency-Replayed: true" || { echo "FAIL      replay header"; fail=1; }
expect "POST project same key, other body (409)" 409 "${W[@]}" "${JSON[@]}" -H "Idempotency-Key: $KEY-p" -X POST -d '{"name":"Other"}' "$BASE/v1/projects"; bodyhas 'idempotency_conflict'
printf '{"name":"\xc3\x81rv\xc3\xadzt\xc5\xb1r\xc5\x91 t\xc3\xbck\xc3\xb6rf\xc3\xbar\xc3\xb3g\xc3\xa9p"}' > /tmp/nx-utf8.$$
expect "POST project with raw UTF-8 bytes (201)" 201 "${W[@]}" "${JSON[@]}" -H "Idempotency-Key: $KEY-8" -X POST --data-binary @/tmp/nx-utf8.$$ "$BASE/v1/projects"; bodyhas "$(printf '\xc3\x81rv\xc3\xadzt\xc5\xb1r\xc5\x91')"
UID8=$(sed -n 's/^{"id":"\([^"]*\)".*/\1/p' /tmp/nx-body.$$)
expect "POST task (201)" 201 "${W[@]}" "${JSON[@]}" -H "Idempotency-Key: $KEY-t" -X POST -d "{\"project_id\":\"$PID\",\"title\":\"Smoke feladat\",\"due_date\":\"2027-09-01\",\"due_time\":\"09:30\"}" "$BASE/v1/tasks"
TID=$(sed -n 's/^{"id":"\([^"]*\)".*/\1/p' /tmp/nx-body.$$)
expect "POST task with an unknown field (422)" 422 "${W[@]}" "${JSON[@]}" -H "Idempotency-Key: $KEY-u" -X POST -d "{\"project_id\":\"$PID\",\"title\":\"x\",\"bogus\":1}" "$BASE/v1/tasks"; bodyhas 'unknown_field'
expect "POST task with text/plain (415)" 415 "${W[@]}" -H "Content-Type: text/plain" -H "Idempotency-Key: $KEY-v" -X POST -d '{}' "$BASE/v1/tasks"
printf '{"project_id":"%s","title":"x","notes":"%s"}' "$PID" "$(head -c 70000 /dev/zero | tr '\0' 'n')" > /tmp/nx-big.$$
expect "POST task over 64 KiB (413)" 413 "${W[@]}" "${JSON[@]}" -H "Idempotency-Key: $KEY-w" -X POST --data-binary @/tmp/nx-big.$$ "$BASE/v1/tasks"
expect "PATCH task without If-Match (428)" 428 "${W[@]}" "${JSON[@]}" -X PATCH -d '{"status":"done"}' "$BASE/v1/tasks/$TID"
expect "PATCH task with a weak tag (400)" 400 "${W[@]}" "${JSON[@]}" -H 'If-Match: W/"task-v1-1"' -X PATCH -d '{"status":"done"}' "$BASE/v1/tasks/$TID"
expect "PATCH task with a stale tag (412)" 412 "${W[@]}" "${JSON[@]}" -H 'If-Match: "task-v1-9"' -X PATCH -d '{"status":"done"}' "$BASE/v1/tasks/$TID"
expect "PATCH task done (200, ETag v2, completed_at)" 200 "${W[@]}" "${JSON[@]}" -H 'If-Match: "task-v1-1"' -X PATCH -d '{"status":"done"}' -D /tmp/nx-hdr.$$ "$BASE/v1/tasks/$TID"; bodyhas '"completed_at":"20'
grep -qi '^etag: "task-v1-2"' /tmp/nx-hdr.$$ && echo "ok        ETag \"task-v1-2\"" || { echo "FAIL      ETag after PATCH"; fail=1; }
expect "PUT task (200, no ETag header)" 200 "${W[@]}" "${JSON[@]}" -H 'If-Match: "task-v1-2"' -X PUT -d '{"parent_id":null,"title":"Csere","notes":"","status":"open","priority":"low","due_date":null,"due_time":null,"sort_order":3}' -D /tmp/nx-hdr.$$ "$BASE/v1/tasks/$TID"; bodyhas '"completed_at":null'
grep -qi '^etag:' /tmp/nx-hdr.$$ && { echo "FAIL      PUT must not carry an ETag"; fail=1; } || echo "ok        no ETag on PUT"
expect "DELETE project with a live task (409)" 409 "${A[@]}" -H 'If-Match: "project-v1-1"' -X DELETE "$BASE/v1/projects/$PID"; bodyhas 'resource_not_empty'
expect "DELETE task with a read+write token (403)" 403 "${W[@]}" -H 'If-Match: "task-v1-3"' -X DELETE "$BASE/v1/tasks/$TID"
expect "DELETE task (204)" 204 "${A[@]}" -H 'If-Match: "task-v1-3"' -X DELETE "$BASE/v1/tasks/$TID"
expect "GET deleted task (404)" 404 "${A[@]}" "$BASE/v1/tasks/$TID"
expect "DELETE project (204)" 204 "${A[@]}" -H 'If-Match: "project-v1-1"' -X DELETE "$BASE/v1/projects/$PID"
expect "other account cannot touch A's task (404)" 404 -H "Authorization: Bearer $(j tokens.allB)" "${JSON[@]}" -H 'If-Match: "task-v1-1"' -X PATCH -d '{"title":"x"}' "$BASE/v1/tasks/$T1"
expect "DELETE the UTF-8 project (204)" 204 "${A[@]}" -H 'If-Match: "project-v1-1"' -X DELETE "$BASE/v1/projects/$UID8"
rm -f /tmp/nx-big.$$ /tmp/nx-utf8.$$
rm -f /tmp/nx-body.$$ /tmp/nx-hdr.$$
[ $fail = 0 ] && echo "ALL curl EXPECTATIONS PASSED" || { echo "SOME curl EXPECTATIONS FAILED"; exit 1; }

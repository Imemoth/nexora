#!/usr/bin/env bash
# curl smoke test of REST API v1 round 1 against a locally running demo server (tools/demo-server.ts).
#   bash examples/curl-smoke.sh <fixture.json>
# Reads base URL, ids and the SYNTHETIC tokens from the fixture file. Exits non-zero on the first failed expectation.
set -u
FIX="${1:?usage: curl-smoke.sh <fixture.json>}"
j() { node -e "const f=JSON.parse(require('fs').readFileSync(process.argv[1],'utf8'));const v=process.argv[2].split('.').reduce((o,k)=>o[k],f);process.stdout.write(String(v))" "$FIX" "$1"; }
BASE=$(j baseUrl); FULL=$(j tokens.full); TASKS=$(j tokens.tasksOnly); OTHER=$(j tokens.otherAccount); ALLOW=$(j tokens.allowlist)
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
expect "POST not implemented yet (405)" 405 "${H[@]}" -X POST "$BASE/v1/tasks"
rm -f /tmp/nx-body.$$ /tmp/nx-hdr.$$
[ $fail = 0 ] && echo "ALL curl EXPECTATIONS PASSED" || { echo "SOME curl EXPECTATIONS FAILED"; exit 1; }

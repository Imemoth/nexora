#!/usr/bin/env bash
# Multi-session tests for the organisation pilot (schema nexora_org). Disposable LOCAL server only; commits data.
# Every call goes through the public wrappers as role authenticated with request.jwt.claims, like PostgREST.
#
# A  revoke first: the admin revokes Éva inside an open transaction; Éva's write arrives meanwhile.
#    Expected: the write WAITS for the revoke, then gets not_found (NXG01); nothing is written.
# B  write first: Éva's write is inside an open transaction; the admin revokes meanwhile.
#    Expected: the revoke WAITS for the write; the write commits; after the revoke a replay of the same request_id
#    gets not_found (the stored answer is not handed out) and a new write gets not_found.
# C  member suspension (org-exclusive lock) during an open write: the suspension waits; afterwards the write is refused.
# D  two concurrent writes with the same base_version: exactly one ok, the other stale_version (NXG04); no merge.
# NEGATIVE CONTROL for B: with the organisation/project locks removed, the revoke does NOT wait and the write
#    commits AFTER the revocation (the race the locks close), so scenario B is sensitive to the locks.
set -uo pipefail
case "${PGHOST:-}" in /*|localhost|127.0.0.1) ;; *) echo "refusing: local server only" >&2; exit 2;; esac
cd "$(dirname "$0")/../.."
REAL="${1:-nx_test}"; CTRL="${REAL}_orgnolock"
PS="psql -q -tA -v ON_ERROR_STOP=0 -v VERBOSITY=verbose"   # verbose: errors carry the SQLSTATE (NXG..)
FAILS=0
newid() { cat /proc/sys/kernel/random/uuid; }
# client request id: UUIDv7 with the current time
rid() { python3 -c "import os,time,uuid; ms=int(time.time()*1000); b=bytearray(ms.to_bytes(6,'big')+os.urandom(10)); b[6]=0x70|(b[6]&0x0f); b[8]=0x80|(b[8]&0x3f); print(uuid.UUID(bytes=bytes(b)))"; }
claims() { echo "select set_config('request.jwt.claims','{\"sub\":\"$1\",\"role\":\"authenticated\",\"is_anonymous\":false}', false); set role authenticated;"; }
call() { $PS -d "$1" -c "$(claims "$2") select public.nexora_org_$3;" 2>&1 | grep -vE '^(set_config|SET)?$' | grep -E '^\{|ERROR' | tail -1; }
sql() { $PS -d "$1" -c "$2"; }
now_ms() { date +%s%3N; }
check() { if [[ "$2" == "1" ]]; then echo "  ok   $1"; else echo "  FAIL $1"; FAILS=$((FAILS+1)); fi; }

build_control() {
  $PS -d postgres -c "drop database if exists $CTRL" -c "create database $CTRL" >/dev/null 2>&1
  sed '/^create role/d' tests/00_bootstrap_local.sql > /tmp/_boot_org.sql
  $PS -d "$CTRL" -f /tmp/_boot_org.sql >/dev/null 2>&1
  for f in migrations/*.sql; do $PS -d "$CTRL" -f "$f" >/dev/null 2>&1; done
  # remove ONLY the serialisation: the locks become no-ops, everything else is the real code
  for fn in lock_org_shared:p_org lock_org:p_org lock_project:p_project; do
    $PS -d "$CTRL" -c "create or replace function nexora_org.${fn%%:*}(${fn##*:} uuid) returns void language plpgsql set search_path = '' as 'begin end'" >/dev/null
  done
}

# fixture: org with admin H and member E (editor on project P), task T. Sets H E P T ORG in the caller.
fixture() {
  local db=$1
  H=$(newid); E=$(newid)
  sql "$db" "alter table auth.users add column if not exists email text" >/dev/null 2>&1
  sql "$db" "insert into auth.users(id, email) values ('$H', 'h-$H@example.test'), ('$E', 'e-$E@example.test')" >/dev/null
  ORG=$(sql "$db" "select nexora_org.create_org('Párhuzamos (teszt)', '$H')" | tail -1)
  call "$db" "$H" "admin_member_add('$ORG', 'e-$E@example.test', 'member', '$(rid)')" >/dev/null
  P=$(call "$db" "$H" "admin_project_create('$ORG', 'Párhuzamos projekt', '$(rid)')" | python3 -c "import sys,json; print(json.load(sys.stdin)['project']['id'])")
  call "$db" "$H" "admin_grant('$P', '$E', 'editor', '$(rid)')" >/dev/null
  T=$(call "$db" "$E" "task_create('$P', '{\"title\":\"Közös feladat\"}', '$(rid)')" | python3 -c "import sys,json; print(json.load(sys.stdin)['task']['id'])")
}
ver() { sql "$1" "select version from nexora_org.tasks where id = '$2'" | tail -1; }
notes() { sql "$1" "select coalesce(notes, '') from nexora_org.tasks where id = '$2'" | tail -1; }

scenario_a() {
  local db=$REAL v t0 t1 out
  echo "== A: revoke in an open transaction, write arrives meanwhile"
  fixture "$db"; v=$(ver "$db" "$T")
  ( $PS -d "$db" -c "$(claims "$H") begin; select public.nexora_org_admin_revoke('$P', '$E', '$(rid)'); select pg_sleep(2.5); commit;" >/dev/null 2>&1 ) &
  sleep 0.7
  t0=$(now_ms); out=$(call "$db" "$E" "task_update('$T', $v, '{\"notes\":\"A írás\"}', '$(rid)')"); t1=$(now_ms)
  wait
  echo "  write answer: $out (waited $((t1 - t0)) ms)"
  check "A_write_waited_for_revoke" "$([[ $((t1 - t0)) -ge 1200 ]] && echo 1)"
  check "A_write_refused_not_found" "$([[ "$out" == *NXG01* || "$out" == *not_found* ]] && echo 1)"
  check "A_nothing_written" "$([[ "$(notes "$db" "$T")" == "" && "$(ver "$db" "$T")" == "$v" ]] && echo 1)"
}

scenario_b() {  # $1 db, $2 label -> sets REV_WAIT, ORDER (write_commit<=revoke_commit?), and checks when $3 = real
  local db=$1 v t0 t1 rq out out2 out3
  fixture "$db"; v=$(ver "$db" "$T"); rq=$(rid)
  ( $PS -d "$db" -c "$(claims "$E") begin; select public.nexora_org_task_update('$T', $v, '{\"notes\":\"B írás\"}', '$rq'); select pg_sleep(2.5); commit;" >/dev/null 2>&1 ) &
  local wpid=$!
  sleep 0.7
  t0=$(now_ms); call "$db" "$H" "admin_revoke('$P', '$E', '$(rid)')" >/dev/null; t1=$(now_ms)
  local revoke_done=$t1
  wait $wpid; local write_done; write_done=$(now_ms)
  REV_WAIT=$((t1 - t0))
  # did the write commit before the revoke returned? (with locks: revoke returns only after the write committed)
  WRITE_AFTER_REVOKE=$([[ $write_done -gt $((revoke_done + 300)) ]] && echo 1 || echo 0)
  WRITTEN=$([[ "$(notes "$db" "$T")" == "B írás" ]] && echo 1 || echo 0)
  out2=$(call "$db" "$E" "task_update('$T', $v, '{\"notes\":\"B írás\"}', '$rq')")
  out3=$(call "$db" "$E" "task_update('$T', $((v + 1)), '{\"notes\":\"B új írás\"}', '$(rid)')")
  REPLAY=$out2; NEWW=$out3
}

scenario_c() {
  local db=$REAL v t0 t1 out
  echo "== C: member suspension while a write is open"
  fixture "$db"; v=$(ver "$db" "$T")
  ( $PS -d "$db" -c "$(claims "$E") begin; select public.nexora_org_task_update('$T', $v, '{\"notes\":\"C írás\"}', '$(rid)'); select pg_sleep(2.5); commit;" >/dev/null 2>&1 ) &
  sleep 0.7
  t0=$(now_ms); call "$db" "$H" "admin_member_update('$ORG', '$E', 'member', 'suspended', '$(rid)')" >/dev/null; t1=$(now_ms)
  wait
  out=$(call "$db" "$E" "task_update('$T', $((v + 1)), '{\"notes\":\"C új\"}', '$(rid)')")
  echo "  suspension waited $((t1 - t0)) ms; next write: $out"
  check "C_suspension_waited_for_write" "$([[ $((t1 - t0)) -ge 1200 ]] && echo 1)"
  check "C_open_write_committed_once" "$([[ "$(notes "$db" "$T")" == "C írás" && "$(ver "$db" "$T")" == "$((v + 1))" ]] && echo 1)"
  check "C_write_after_suspension_refused" "$([[ "$out" == *NXG01* ]] && echo 1)"
}

scenario_d() {
  local db=$REAL v o1 o2
  echo "== D: two concurrent writes on the same base_version"
  fixture "$db"; v=$(ver "$db" "$T")
  call "$db" "$E" "task_update('$T', $v, '{\"notes\":\"D egyik\"}', '$(rid)')" > /tmp/_org_d1 &
  call "$db" "$E" "task_update('$T', $v, '{\"status\":\"done\"}', '$(rid)')" > /tmp/_org_d2 &
  wait
  o1=$(cat /tmp/_org_d1); o2=$(cat /tmp/_org_d2)
  local ok=0 stale=0
  for o in "$o1" "$o2"; do [[ "$o" == '{"task"'* ]] && ok=$((ok+1)); [[ "$o" == *NXG04* ]] && stale=$((stale+1)); done
  echo "  answers: ok=$ok stale=$stale; version $v -> $(ver "$db" "$T")"
  check "D_one_ok_one_stale" "$([[ $ok -eq 1 && $stale -eq 1 ]] && echo 1)"
  check "D_no_merge" "$([[ "$(ver "$db" "$T")" == "$((v + 1))" ]] && echo 1)"
}

scenario_a
echo "== B: write in an open transaction, revoke arrives meanwhile"
scenario_b "$REAL"
echo "  revoke waited $REV_WAIT ms; replay after revoke: $REPLAY; new write: $NEWW"
check "B_revoke_waited_for_write" "$([[ $REV_WAIT -ge 1200 ]] && echo 1)"
check "B_write_committed_before_revoke" "$([[ $WRITE_AFTER_REVOKE == 0 && $WRITTEN == 1 ]] && echo 1)"
check "B_replay_after_revoke_not_found" "$([[ "$REPLAY" == *NXG01* ]] && echo 1)"
check "B_new_write_after_revoke_not_found" "$([[ "$NEWW" == *NXG01* ]] && echo 1)"
scenario_c
scenario_d

echo "== NEGATIVE CONTROL: scenario B without the organisation/project locks"
build_control
scenario_b "$CTRL"
echo "  control: revoke waited $REV_WAIT ms; write committed after the revoke returned: $WRITE_AFTER_REVOKE; written: $WRITTEN"
check "CTRL_race_reproduced_without_locks" "$([[ $REV_WAIT -lt 800 && $WRITE_AFTER_REVOKE == 1 && $WRITTEN == 1 ]] && echo 1)"
$PS -d postgres -c "drop database if exists $CTRL" >/dev/null

if [[ $FAILS -eq 0 ]]; then echo "ORG PILOT CONCURRENCY PASSED"; else echo "ORG PILOT CONCURRENCY: $FAILS FAILED"; exit 1; fi

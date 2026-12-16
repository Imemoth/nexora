-- REST API v1 x recoverable Trash (migration 20261216100000_nexora_api_trash.sql, after 20261215100000_nexora_trash.sql). Rollback-only.
-- Final-state suite. Synthetic data. Proves that the REST write entry points treat a trashed row exactly like a tombstone
-- (404 / not found, nothing created under it), never set or clear trashed_at, keep REST DELETE a permanent tombstone, count
-- trashed content as content for the emptiness rules, ignore trashed projects for "last_project", and that the desktop can
-- still restore every row the rejected REST calls tried to touch.
begin;
\ir s2_helpers.sql


-- One statement as the API runtime role, with the caller's identity in request.jwt.claims (no role switch: the write
-- functions are SECURITY DEFINER and are the ONLY way the runtime role can change synchronized data).
create function pg_temp.w(uid uuid, stmt text) returns jsonb language plpgsql as $$
declare r jsonb; d text;
begin
  execute 'set local session authorization nexora_api';
  begin
    if uid is not null then
      perform set_config('request.jwt.claims', jsonb_build_object('sub', uid, 'role', 'authenticated')::text, true);
    end if;
    execute stmt into r;
  exception when others then
    get stacked diagnostics d = pg_exception_detail;
    r := jsonb_build_object('error', jsonb_build_object('sqlstate', sqlstate, 'message', sqlerrm, 'detail', d));
  end;
  reset session authorization;
  perform set_config('request.jwt.claims', '', true);
  return r;
end $$;

create function pg_temp.detail_of(r jsonb) returns text language sql immutable as $$ select r -> 'error' ->> 'detail' $$;
create function pg_temp.k(s text) returns bytea language sql as $$ select sha256(convert_to(s, 'utf8')) $$;
create function pg_temp.etag(kind text, v text) returns text language sql as $$ select format('"%s-v1-%s"', kind, v) $$;

create function pg_temp.pcreate(uid uuid, nm text, so int default null, key text default 'k', hsh text default 'h', client text default 'c1', allow uuid[] default null) returns jsonb
language sql as $$ select pg_temp.w(uid, format('select nexora_rest.project_create(%L::uuid[], %L, %L, %L::bytea, %L, %L::int)', allow, client, key, pg_temp.k(hsh), nm, so)) $$;
create function pg_temp.pupdate(uid uuid, id uuid, tag text, patch jsonb, allow uuid[] default null) returns jsonb
language sql as $$ select pg_temp.w(uid, format('select nexora_rest.project_update(%L::uuid[], %L, %L, %L::jsonb)', allow, id, tag, patch)) $$;
create function pg_temp.pdelete(uid uuid, id uuid, tag text, allow uuid[] default null) returns jsonb
language sql as $$ select pg_temp.w(uid, format('select nexora_rest.project_delete(%L::uuid[], %L, %L)', allow, id, tag)) $$;
create function pg_temp.tcreate(uid uuid, input jsonb, key text default 'k', hsh text default 'h', client text default 'c1', allow uuid[] default null) returns jsonb
language sql as $$ select pg_temp.w(uid, format('select nexora_rest.task_create(%L::uuid[], %L, %L, %L::bytea, %L::jsonb)', allow, client, key, pg_temp.k(hsh), input)) $$;
create function pg_temp.tupdate(uid uuid, id uuid, tag text, patch jsonb, allow uuid[] default null) returns jsonb
language sql as $$ select pg_temp.w(uid, format('select nexora_rest.task_update(%L::uuid[], %L, %L, %L::jsonb)', allow, id, tag, patch)) $$;
create function pg_temp.tdelete(uid uuid, id uuid, tag text, allow uuid[] default null) returns jsonb
language sql as $$ select pg_temp.w(uid, format('select nexora_rest.task_delete(%L::uuid[], %L, %L)', allow, id, tag)) $$;

create function pg_temp.v(eid uuid) returns bigint language sql as $f$ select coalesce((select version from public.tasks where id = eid), (select version from public.projects where id = eid)) $f$;
create function pg_temp.m(eid uuid) returns jsonb language sql as $f$ select jsonb_build_object('id', eid, 'base_version', pg_temp.v(eid)) $f$;
create function pg_temp.msg_of(r jsonb) returns text language sql immutable as $$ select r -> 'error' ->> 'message' $$;

do $$
declare
  a uuid := pg_temp.u('aaaaaaaa', 1); b uuid := pg_temp.u('bbbbbbbb', 1); dev uuid := pg_temp.u('d0000000', 1);
  r jsonb; p1 uuid; p2 uuid; t1 uuid; t2 uuid; t3 uuid; t4 uuid; pa uuid; pb uuid; ta uuid;
  bat1 uuid := pg_temp.u('b4000000', 1); bat2 uuid := pg_temp.u('b4000000', 2); bat3 uuid := pg_temp.u('b4000000', 3); bat4 uuid := pg_temp.u('b4000000', 4);
  v0 bigint; tr jsonb;
begin
  perform pg_temp.mkuser(a); perform pg_temp.mkuser(b);
  perform pg_temp.reg(a, dev);
  p1 := (pg_temp.pcreate(a, 'P1', 0, 'kp1') -> 'row' ->> 'id')::uuid;
  p2 := (pg_temp.pcreate(a, 'P2', 1, 'kp2') -> 'row' ->> 'id')::uuid;
  t1 := (pg_temp.tcreate(a, jsonb_build_object('project_id', p1, 'title', 'parent'), 'kt1') -> 'row' ->> 'id')::uuid;
  t2 := (pg_temp.tcreate(a, jsonb_build_object('project_id', p1, 'title', 'child', 'parent_id', t1), 'kt2') -> 'row' ->> 'id')::uuid;
  t3 := (pg_temp.tcreate(a, jsonb_build_object('project_id', p1, 'title', 'other'), 'kt3') -> 'row' ->> 'id')::uuid;
  t4 := (pg_temp.tcreate(a, jsonb_build_object('project_id', p2, 'title', 'in P2'), 'kt4') -> 'row' ->> 'id')::uuid;

  ---------------------------------------------------------------- a trashed task tree is a tombstone-like "not found" for REST
  tr := pg_temp.c(a, dev, 'task', t1, 'trash', pg_temp.v(t1), jsonb_build_object('batch_id', bat1, 'tree', jsonb_build_array(pg_temp.m(t2))));
  perform pg_temp.assert('setup_task_tree_trashed', tr ->> 'status' = 'applied');
  v0 := pg_temp.v(t1);
  r := pg_temp.tupdate(a, t1, pg_temp.etag('task', v0::text), '{"title":"REST"}');
  perform pg_temp.assert('trashed_task_update_is_not_found', pg_temp.err(r) = 'NXR01' and pg_temp.msg_of(r) = 'not_found');
  r := pg_temp.tdelete(a, t1, pg_temp.etag('task', v0::text));
  perform pg_temp.assert('trashed_task_delete_is_not_found', pg_temp.err(r) = 'NXR01' and pg_temp.msg_of(r) = 'not_found');
  perform pg_temp.assert('trashed_task_untouched_by_rest', (select version = v0 and title = 'parent' and deleted_at is null and trashed_at is not null and trash_batch_id = bat1 from public.tasks where id = t1));
  r := pg_temp.tcreate(a, jsonb_build_object('project_id', p1, 'title', 'under trashed', 'parent_id', t1), 'kx1');
  perform pg_temp.assert('create_under_trashed_parent_is_invalid_reference', pg_temp.err(r) = 'NXR02' and pg_temp.msg_of(r) = 'parent_id');
  r := pg_temp.tupdate(a, t3, pg_temp.etag('task', pg_temp.v(t3)::text), jsonb_build_object('parent_id', t1));
  perform pg_temp.assert('move_under_trashed_parent_is_invalid_reference', pg_temp.err(r) = 'NXR02');
  perform pg_temp.assert('rejected_rest_calls_created_nothing', (select count(*) from public.tasks where owner_id = a) = 4);

  ---------------------------------------------------------------- restore works after the rejected REST attempts; REST sees it again
  r := pg_temp.c(a, dev, 'task', t1, 'restore', pg_temp.v(t1), jsonb_build_object('batch_id', bat1));
  perform pg_temp.assert('desktop_restore_applied', r ->> 'status' = 'applied' and (r ->> 'tree_restored')::int = 2);
  r := pg_temp.tupdate(a, t1, pg_temp.etag('task', pg_temp.v(t1)::text), '{"title":"REST after restore"}');
  perform pg_temp.assert('rest_update_after_restore_works_with_the_restore_version', r -> 'row' ->> 'title' = 'REST after restore' and (r ->> 'changed')::boolean);
  perform pg_temp.assert('rest_write_never_touches_trashed_at', (select trashed_at is null and trash_batch_id is null from public.tasks where id = t1));

  ---------------------------------------------------------------- emptiness counts trashed content
  tr := pg_temp.c(a, dev, 'task', t2, 'trash', pg_temp.v(t2), jsonb_build_object('batch_id', bat2, 'tree', '[]'::jsonb));
  r := pg_temp.tdelete(a, t1, pg_temp.etag('task', pg_temp.v(t1)::text));
  perform pg_temp.assert('task_with_only_a_trashed_child_is_not_empty', pg_temp.err(r) = 'NXR01' and pg_temp.msg_of(r) = 'resource_not_empty');
  tr := pg_temp.c(a, dev, 'task', t4, 'trash', pg_temp.v(t4), jsonb_build_object('batch_id', bat3, 'tree', '[]'::jsonb));
  r := pg_temp.pdelete(a, p2, pg_temp.etag('project', pg_temp.v(p2)::text));
  perform pg_temp.assert('project_with_only_a_trashed_task_is_not_empty', pg_temp.err(r) = 'NXR01' and pg_temp.msg_of(r) = 'resource_not_empty');

  ---------------------------------------------------------------- a trashed project
  tr := pg_temp.c(a, dev, 'project', p2, 'trash', pg_temp.v(p2), jsonb_build_object('batch_id', bat4, 'tree', '[]'::jsonb));
  perform pg_temp.assert('setup_project_trashed', tr ->> 'status' = 'applied');
  v0 := pg_temp.v(p2);
  r := pg_temp.pupdate(a, p2, pg_temp.etag('project', v0::text), '{"name":"REST"}');
  perform pg_temp.assert('trashed_project_update_is_not_found', pg_temp.err(r) = 'NXR01' and pg_temp.msg_of(r) = 'not_found');
  r := pg_temp.pdelete(a, p2, pg_temp.etag('project', v0::text));
  perform pg_temp.assert('trashed_project_delete_is_not_found', pg_temp.err(r) = 'NXR01' and pg_temp.msg_of(r) = 'not_found');
  r := pg_temp.tcreate(a, jsonb_build_object('project_id', p2, 'title', 'into trashed project'), 'kx2');
  perform pg_temp.assert('create_in_trashed_project_is_not_found', pg_temp.err(r) = 'NXR01' and pg_temp.msg_of(r) = 'not_found');
  perform pg_temp.assert('trashed_project_untouched_by_rest', (select version = v0 and name = 'P2' and deleted_at is null and trashed_at is not null from public.projects where id = p2));
  r := pg_temp.pdelete(a, p1, pg_temp.etag('project', pg_temp.v(p1)::text));
  perform pg_temp.assert('trashed_project_is_not_another_live_project', pg_temp.err(r) in ('NXR01') and pg_temp.msg_of(r) in ('last_project', 'resource_not_empty'));

  ---------------------------------------------------------------- idempotent replay of a POST whose resource is trashed
  ta := (pg_temp.tcreate(a, jsonb_build_object('project_id', p1, 'title', 'replay me'), 'krep', 'hrep') -> 'row' ->> 'id')::uuid;
  tr := pg_temp.c(a, dev, 'task', ta, 'trash', pg_temp.v(ta), jsonb_build_object('batch_id', pg_temp.u('b4000000', 9), 'tree', '[]'::jsonb));
  r := pg_temp.tcreate(a, jsonb_build_object('project_id', p1, 'title', 'replay me'), 'krep', 'hrep');
  perform pg_temp.assert('replay_of_a_trashed_resource_is_not_found', pg_temp.err(r) = 'NXR01' and pg_temp.msg_of(r) = 'not_found');
  perform pg_temp.c(a, dev, 'task', ta, 'restore', pg_temp.v(ta), jsonb_build_object('batch_id', pg_temp.u('b4000000', 9)));
  r := pg_temp.tcreate(a, jsonb_build_object('project_id', p1, 'title', 'replay me'), 'krep', 'hrep');
  perform pg_temp.assert('replay_after_restore_returns_the_stored_original', (r ->> 'replayed')::boolean and r -> 'row' ->> 'id' = ta::text);

  ---------------------------------------------------------------- REST DELETE is still the permanent tombstone
  r := pg_temp.tdelete(a, ta, pg_temp.etag('task', pg_temp.v(ta)::text));
  perform pg_temp.assert('rest_delete_of_a_live_task_ok', r is not null and not r ? 'error');
  perform pg_temp.assert('rest_delete_is_a_tombstone_not_trash', (select deleted_at is not null and trashed_at is null and trash_batch_id is null from public.tasks where id = ta));
  r := pg_temp.c(a, dev, 'task', ta, 'restore', pg_temp.v(ta), jsonb_build_object('batch_id', pg_temp.u('b4000000', 8)));
  perform pg_temp.assert('a_rest_tombstone_cannot_be_restored', (select deleted_at is not null and trashed_at is null from public.tasks where id = ta));

  ---------------------------------------------------------------- last_project ignores a trashed project
  pa := (pg_temp.pcreate(b, 'A', 0, 'kba') -> 'row' ->> 'id')::uuid;
  pb := (pg_temp.pcreate(b, 'B', 1, 'kbb') -> 'row' ->> 'id')::uuid;
  perform pg_temp.reg(b, pg_temp.u('d0000000', 2));
  tr := pg_temp.c(b, pg_temp.u('d0000000', 2), 'project', pb, 'trash', pg_temp.v(pb), jsonb_build_object('batch_id', pg_temp.u('b4000000', 7), 'tree', '[]'::jsonb));
  r := pg_temp.pdelete(b, pa, pg_temp.etag('project', pg_temp.v(pa)::text));
  perform pg_temp.assert('last_live_project_cannot_be_deleted_while_the_other_is_trashed', pg_temp.err(r) = 'NXR01' and pg_temp.msg_of(r) = 'last_project');
  perform pg_temp.c(b, pg_temp.u('d0000000', 2), 'project', pb, 'restore', pg_temp.v(pb), jsonb_build_object('batch_id', pg_temp.u('b4000000', 7)));
  r := pg_temp.pdelete(b, pa, pg_temp.etag('project', pg_temp.v(pa)::text));
  perform pg_temp.assert('with_the_other_restored_the_delete_succeeds', not r ? 'error');
end $$;
select count(*) as passed from _r;
rollback;

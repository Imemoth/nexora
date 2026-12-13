-- REST API v1, round 2: the write entry points of the API runtime role (nexora_rest.project_* / task_*). Rollback-only.
-- Final-state suite (runs after S9). All data is synthetic.
-- What is proven here: identity from the verified claims only, the per-owner lock, optimistic concurrency (If-Match tag),
-- transactional idempotency, hierarchy / due-time / completed_at rules, tombstones, and that every write goes through the
-- existing guard triggers (version, field_versions, change_seq) so the desktop pull sees it.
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

do $$
declare
  a uuid := pg_temp.u('aaaaaaaa', 1); b uuid := pg_temp.u('bbbbbbbb', 1); anon_u uuid := pg_temp.u('cccccccc', 1);
  r jsonb; r2 jsonb; p1 uuid; p2 uuid; pb uuid; t1 uuid; t2 uuid; t3 uuid; t4 uuid; seq0 bigint; seq1 bigint; v_fv jsonb;
  dev uuid := pg_temp.u('d0000000', 1);
begin
  perform pg_temp.mkuser(a); perform pg_temp.mkuser(b);
  insert into auth.users(id, is_anonymous) values (anon_u, true);

  -- ===== identity =====
  r := pg_temp.w(null, 'select nexora_rest.project_create(null::uuid[], ''c1'', ''k'', ''\x00''::bytea, ''x'', null)');
  perform pg_temp.assert('no_claims_is_unauthenticated', pg_temp.err(r) = '28000');
  r := pg_temp.pcreate(anon_u, 'anon project');
  perform pg_temp.assert('anonymous_user_is_refused', pg_temp.err(r) = '42501');

  -- ===== projects: create =====
  seq0 := (select last_value from nexora_private.change_seq);
  r := pg_temp.pcreate(a, 'Első projekt', 5, 'key-1', 'body-1');
  perform pg_temp.assert('project_create_succeeds', r ->> 'replayed' = 'false' and r -> 'row' ->> 'name' = 'Első projekt');
  p1 := (r -> 'row' ->> 'id')::uuid;
  perform pg_temp.assert('project_row_has_exactly_the_contract_keys',
    (select array_agg(k order by k) from jsonb_object_keys(r -> 'row') k) = array['created_at','id','name','sort_order','updated_at','version']);
  perform pg_temp.assert('project_representation_formats',
    r -> 'row' ->> 'version' = '1' and jsonb_typeof(r -> 'row' -> 'sort_order') = 'number' and (r -> 'row' ->> 'sort_order') = '5'
    and r -> 'row' ->> 'created_at' ~ '^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d{1,6})?Z$' and r -> 'row' ->> 'created_at' !~ '0Z$|\.Z$');
  perform pg_temp.assert('project_is_owned_by_the_caller_and_goes_through_the_guard',
    (select owner_id = a and version = 1 and change_seq > seq0 and field_versions = '{}'::jsonb from public.projects where id = p1));
  r := pg_temp.pcreate(a, 'Második', null, 'key-2', 'body-2');
  p2 := (r -> 'row' ->> 'id')::uuid;
  perform pg_temp.assert('omitted_sort_order_is_the_next_free_place_among_live_projects', (r -> 'row' ->> 'sort_order') = '6');
  r := pg_temp.pcreate(b, 'B projekt', 0, 'key-1', 'body-1');
  pb := (r -> 'row' ->> 'id')::uuid;
  perform pg_temp.assert('same_key_of_another_owner_is_independent', r ->> 'replayed' = 'false' and pb <> p1);

  -- idempotency
  r := pg_temp.pcreate(a, 'Első projekt', 5, 'key-1', 'body-1');
  perform pg_temp.assert('same_key_same_request_replays_the_original_with_the_same_id', r ->> 'replayed' = 'true' and (r -> 'row' ->> 'id')::uuid = p1);
  perform pg_temp.assert('replay_creates_no_second_row', (select count(*) from public.projects where owner_id = a) = 2);
  r := pg_temp.pcreate(a, 'Más név', 5, 'key-1', 'body-DIFFERENT');
  perform pg_temp.assert('same_key_other_content_is_an_idempotency_conflict', pg_temp.err(r) = 'NXR01' and pg_temp.msg(r) = 'idempotency_conflict');
  perform pg_temp.assert('conflict_creates_nothing', (select count(*) from public.projects where owner_id = a) = 2);
  r := pg_temp.pcreate(a, 'Első projekt', 5, 'key-1', 'body-1', 'c2');
  perform pg_temp.assert('same_key_other_client_is_independent', r ->> 'replayed' = 'false' and (r -> 'row' ->> 'id')::uuid <> p1);
  update nexora_rest.idempotency set created_at = now() - interval '8 days' where owner_id = a and key = 'key-1' and client_key = 'c1';
  r := pg_temp.pcreate(a, 'Első projekt', 5, 'key-1', 'body-1');
  perform pg_temp.assert('an_expired_key_is_a_new_request', r ->> 'replayed' = 'false' and (r -> 'row' ->> 'id')::uuid <> p1);
  r := pg_temp.pcreate(a, 'Allowlisted', 0, 'key-9', 'b9', 'c1', array[p1]);
  perform pg_temp.assert('allow_listed_token_cannot_create_projects', pg_temp.err(r) = 'NXR01' and pg_temp.msg(r) = 'forbidden_scope');

  -- ===== projects: update, optimistic concurrency =====
  r := pg_temp.pupdate(a, p1, pg_temp.etag('project', '99'), '{"name":"X"}');
  perform pg_temp.assert('stale_tag_is_refused', pg_temp.err(r) = 'NXR01' and pg_temp.msg(r) = 'stale_version');
  r := pg_temp.pupdate(a, p1, pg_temp.etag('task', '1'), '{"name":"X"}');
  perform pg_temp.assert('a_tag_of_another_resource_kind_is_stale', pg_temp.msg(r) = 'stale_version');
  perform pg_temp.assert('stale_write_changed_nothing', (select name = 'Első projekt' and version = 1 from public.projects where id = p1));
  r := pg_temp.pupdate(a, p1, pg_temp.etag('project', '1'), '{"name":"Új név","sort_order":9}');
  perform pg_temp.assert('current_tag_updates', r ->> 'changed' = 'true' and r -> 'row' ->> 'version' = '2' and r -> 'row' ->> 'name' = 'Új név' and r -> 'row' ->> 'sort_order' = '9');
  select field_versions into v_fv from public.projects where id = p1;
  perform pg_temp.assert('guard_tracks_the_changed_fields', v_fv = '{"name":2,"sort_order":2}'::jsonb);
  r := pg_temp.pupdate(a, p1, pg_temp.etag('project', '2'), '{"name":"Új név"}');
  perform pg_temp.assert('an_unchanged_request_does_not_bump_the_version', r ->> 'changed' = 'false' and r -> 'row' ->> 'version' = '2');
  r := pg_temp.pupdate(a, p1, pg_temp.etag('project', '2'), '{"sort_order":9}');
  perform pg_temp.assert('partial_patch_keeps_the_other_fields', r ->> 'changed' = 'false' and r -> 'row' ->> 'name' = 'Új név');
  r := pg_temp.pupdate(b, p1, pg_temp.etag('project', '2'), '{"name":"hijack"}');
  perform pg_temp.assert('another_owner_gets_not_found', pg_temp.err(r) = 'NXR01' and pg_temp.msg(r) = 'not_found');
  r := pg_temp.pupdate(a, p1, pg_temp.etag('project', '2'), '{"name":"hijack"}', array[p2]);
  perform pg_temp.assert('project_outside_the_allow_list_is_not_found', pg_temp.msg(r) = 'not_found');
  r := pg_temp.pupdate(a, p1, pg_temp.etag('project', '2'), '{"name":"allowed"}', array[p1]);
  perform pg_temp.assert('project_inside_the_allow_list_is_writable', r ->> 'changed' = 'true');
  -- a desktop-side change between the API read and write: stale, and no sync conflict row is created
  update public.projects set name = 'desktop edit' where id = p1;
  r := pg_temp.pupdate(a, p1, pg_temp.etag('project', '3'), '{"name":"api edit"}');
  perform pg_temp.assert('concurrent_desktop_edit_makes_the_api_write_stale', pg_temp.msg(r) = 'stale_version');
  perform pg_temp.assert('stale_write_creates_no_sync_conflict', not exists (select 1 from public.sync_conflicts where user_id = a));
  perform pg_temp.assert('the_desktop_edit_survived', (select name from public.projects where id = p1) = 'desktop edit');
  -- an open sync conflict on the entity blocks API writes (the sync path blocks too)
  perform pg_temp.reg(a, dev, 'desktop');
  r := pg_temp.one(a, dev, pg_temp.op(pg_temp.nid(), 'project', p1, 'update', 2, '{"name":"stale desktop edit"}'));
  perform pg_temp.assert('setup_a_sync_conflict_is_open', r ->> 'status' = 'conflict'
    and exists (select 1 from public.sync_conflicts where user_id = a and entity_id = p1 and status = 'open'));
  r := pg_temp.pupdate(a, p1, pg_temp.etag('project', '4'), '{"name":"blocked"}');
  perform pg_temp.assert('open_sync_conflict_blocks_the_api_write', pg_temp.err(r) = 'NXR01' and pg_temp.msg(r) = 'blocked_by_conflict');
  perform pg_temp.assert('a_blocked_write_creates_no_conflict_and_changes_nothing',
    (select count(*) from public.sync_conflicts where user_id = a) = 1 and (select name = 'desktop edit' from public.projects where id = p1));
  -- the block is strictly per resource: the open conflict on p1 does not touch another project of the same account
  r := pg_temp.pupdate(a, p2, pg_temp.etag('project', '1'), '{"name":"neighbour"}');
  perform pg_temp.assert('an_open_conflict_on_one_project_does_not_block_another', r ->> 'changed' = 'true' and r -> 'row' ->> 'name' = 'neighbour');
  update public.sync_conflicts set status = 'resolved_server', resolved_at = now(), resolution_source = 'user'
   where user_id = a and entity_id = p1;

  -- ===== tasks: create =====
  r := pg_temp.tcreate(a, jsonb_build_object('project_id', pb, 'title', 'x'));
  perform pg_temp.assert('task_in_another_owners_project_is_not_found', pg_temp.err(r) = 'NXR01' and pg_temp.msg(r) = 'not_found');
  r := pg_temp.tcreate(a, jsonb_build_object('project_id', pg_temp.u('99999999', 1), 'title', 'x'), 'k2');
  perform pg_temp.assert('task_in_an_unknown_project_is_not_found', pg_temp.msg(r) = 'not_found');
  r := pg_temp.tcreate(a, jsonb_build_object('project_id', p2, 'title', 'Első feladat'), 'tk1', 'tb1');
  t1 := (r -> 'row' ->> 'id')::uuid;
  perform pg_temp.assert('task_defaults', r -> 'row' ->> 'status' = 'open' and r -> 'row' ->> 'priority' = 'none' and r -> 'row' ->> 'notes' = ''
    and r -> 'row' -> 'parent_id' = 'null'::jsonb and r -> 'row' -> 'due_date' = 'null'::jsonb and r -> 'row' -> 'due_time' = 'null'::jsonb
    and r -> 'row' -> 'completed_at' = 'null'::jsonb and r -> 'row' ->> 'sort_order' = '0' and r -> 'row' ->> 'version' = '1');
  perform pg_temp.assert('task_row_has_exactly_the_contract_keys',
    (select array_agg(k order by k) from jsonb_object_keys(r -> 'row') k) = array['completed_at','created_at','due_date','due_time','id','notes','parent_id','priority','project_id','sort_order','status','title','updated_at','version']);
  r := pg_temp.tcreate(a, jsonb_build_object('project_id', p2, 'title', 'Második', 'sort_order', 7, 'priority', 'high', 'due_date', '2027-01-15', 'due_time', '09:00', 'notes', 'jegyzet'), 'tk2', 'tb2');
  t2 := (r -> 'row' ->> 'id')::uuid;
  perform pg_temp.assert('task_with_all_fields', r -> 'row' ->> 'due_date' = '2027-01-15' and r -> 'row' ->> 'due_time' = '09:00' and r -> 'row' ->> 'sort_order' = '7' and r -> 'row' ->> 'notes' = 'jegyzet');
  r := pg_temp.tcreate(a, jsonb_build_object('project_id', p2, 'title', 'Harmadik'), 'tk3', 'tb3');
  t3 := (r -> 'row' ->> 'id')::uuid;
  perform pg_temp.assert('omitted_task_sort_order_is_the_next_place_among_siblings', r -> 'row' ->> 'sort_order' = '8');
  r := pg_temp.tcreate(a, jsonb_build_object('project_id', p2, 'title', 'Gyerek', 'parent_id', t1), 'tk4', 'tb4');
  t4 := (r -> 'row' ->> 'id')::uuid;
  perform pg_temp.assert('child_task_gets_its_own_sibling_sequence', r -> 'row' ->> 'sort_order' = '0' and r -> 'row' ->> 'parent_id' = t1::text);
  r := pg_temp.tcreate(a, jsonb_build_object('project_id', p2, 'title', 'Kész', 'status', 'done'), 'tk5', 'tb5');
  perform pg_temp.assert('a_task_created_done_gets_completed_at', r -> 'row' ->> 'completed_at' is not null and r -> 'row' ->> 'completed_at' ~ 'Z$');
  r := pg_temp.tcreate(a, jsonb_build_object('project_id', p2, 'title', 'x', 'due_time', '09:00'), 'tk6', 'tb6');
  perform pg_temp.assert('time_without_date_is_a_field_error', pg_temp.err(r) = 'NXR02' and pg_temp.msg(r) = 'due_time' and pg_temp.detail_of(r) = 'requires_due_date');
  -- parent rules: one uniform reference error
  r := pg_temp.tcreate(a, jsonb_build_object('project_id', p2, 'title', 'x', 'parent_id', pb), 'tk7', 'tb7');
  perform pg_temp.assert('unknown_or_foreign_parent_is_a_reference_error', pg_temp.err(r) = 'NXR02' and pg_temp.msg(r) = 'parent_id' and pg_temp.detail_of(r) = 'invalid_reference');
  r := pg_temp.tcreate(a, jsonb_build_object('project_id', p1, 'title', 'x', 'parent_id', t1), 'tk8', 'tb8');
  perform pg_temp.assert('parent_in_another_project_is_a_reference_error', pg_temp.msg(r) = 'parent_id');
  update public.tasks set status = 'archived' where id = t3;
  r := pg_temp.tcreate(a, jsonb_build_object('project_id', p2, 'title', 'x', 'parent_id', t3), 'tk9', 'tb9');
  perform pg_temp.assert('archived_parent_takes_no_new_child', pg_temp.msg(r) = 'parent_id');
  update public.tasks set status = 'open' where id = t3;
  r := pg_temp.tcreate(a, jsonb_build_object('project_id', p2, 'title', 'x'), 'tk10', 'tb10', 'c1', array[p1]);
  perform pg_temp.assert('allow_listed_token_cannot_create_in_a_foreign_project', pg_temp.err(r) = 'NXR01' and pg_temp.msg(r) = 'not_found');
  -- idempotency
  r := pg_temp.tcreate(a, jsonb_build_object('project_id', p2, 'title', 'Első feladat'), 'tk1', 'tb1');
  perform pg_temp.assert('task_replay_returns_the_original', r ->> 'replayed' = 'true' and (r -> 'row' ->> 'id')::uuid = t1);
  update public.tasks set title = 'changed after creation' where id = t1;
  r := pg_temp.tcreate(a, jsonb_build_object('project_id', p2, 'title', 'Első feladat'), 'tk1', 'tb1');
  perform pg_temp.assert('replay_is_the_original_response_not_the_current_state', r -> 'row' ->> 'title' = 'Első feladat' and r -> 'row' ->> 'version' = '1');
  r := pg_temp.tcreate(a, jsonb_build_object('project_id', p2, 'title', 'Más'), 'tk1', 'tb-other');
  perform pg_temp.assert('task_key_conflict', pg_temp.msg(r) = 'idempotency_conflict');
  r := pg_temp.tcreate(a, jsonb_build_object('project_id', p2, 'title', 'Első feladat'), 'tk1', 'tb1', 'c1', array[p1]);
  perform pg_temp.assert('replay_respects_a_narrower_allow_list', pg_temp.msg(r) = 'not_found');
  update public.tasks set deleted_at = now() where id = t4;
  r := pg_temp.tcreate(a, jsonb_build_object('project_id', p2, 'title', 'Gyerek', 'parent_id', t1), 'tk4', 'tb4');
  perform pg_temp.assert('replay_of_a_since_deleted_resource_is_not_found_and_creates_no_copy', pg_temp.msg(r) = 'not_found'
    and (select count(*) from public.tasks where title = 'Gyerek' and owner_id = a) = 1);
  update public.tasks set title = 'Első feladat' where id = t1;

  -- ===== tasks: update =====
  seq0 := (select change_seq from public.tasks where id = t2);
  r := pg_temp.tupdate(a, t2, pg_temp.etag('task', '1'), '{"status":"done"}');
  perform pg_temp.assert('done_sets_completed_at', r ->> 'changed' = 'true' and r -> 'row' ->> 'completed_at' is not null and r -> 'row' ->> 'status' = 'done');
  perform pg_temp.assert('task_update_goes_through_the_guard', (select version = 2 and change_seq > seq0 and field_versions ?& array['status','completed_at'] from public.tasks where id = t2));
  r2 := pg_temp.tupdate(a, t2, pg_temp.etag('task', '2'), '{"status":"done","title":"Második (átírva)"}');
  perform pg_temp.assert('staying_done_keeps_completed_at', r2 -> 'row' ->> 'completed_at' = r -> 'row' ->> 'completed_at');
  r := pg_temp.tupdate(a, t2, pg_temp.etag('task', '3'), '{"status":"open"}');
  perform pg_temp.assert('leaving_done_clears_completed_at', r -> 'row' -> 'completed_at' = 'null'::jsonb);
  r := pg_temp.tupdate(a, t2, pg_temp.etag('task', '4'), '{"due_date":"2027-02-01"}');
  perform pg_temp.assert('changing_the_date_keeps_the_time', r -> 'row' ->> 'due_date' = '2027-02-01' and r -> 'row' ->> 'due_time' = '09:00');
  r := pg_temp.tupdate(a, t2, pg_temp.etag('task', '5'), '{"due_time":null}');
  perform pg_temp.assert('clearing_the_time_keeps_the_date', r -> 'row' ->> 'due_date' = '2027-02-01' and r -> 'row' -> 'due_time' = 'null'::jsonb);
  r := pg_temp.tupdate(a, t2, pg_temp.etag('task', '6'), '{"due_time":"10:30"}');
  perform pg_temp.assert('setting_a_time_on_a_dated_task', r -> 'row' ->> 'due_time' = '10:30');
  r := pg_temp.tupdate(a, t2, pg_temp.etag('task', '7'), '{"due_date":null}');
  perform pg_temp.assert('removing_the_date_removes_the_time', r -> 'row' -> 'due_date' = 'null'::jsonb and r -> 'row' -> 'due_time' = 'null'::jsonb);
  r := pg_temp.tupdate(a, t2, pg_temp.etag('task', '8'), '{"due_time":"10:30"}');
  perform pg_temp.assert('time_on_a_task_without_date_is_refused', pg_temp.err(r) = 'NXR02' and pg_temp.msg(r) = 'due_time');
  r := pg_temp.tupdate(a, t2, pg_temp.etag('task', '8'), '{"due_date":null,"due_time":"10:30"}');
  perform pg_temp.assert('null_date_with_a_time_is_refused', pg_temp.err(r) = 'NXR02');
  r := pg_temp.tupdate(a, t2, pg_temp.etag('task', '8'), '{"priority":"low"}');
  perform pg_temp.assert('refused_writes_changed_nothing', r -> 'row' ->> 'version' = '9' and r -> 'row' ->> 'priority' = 'low');
  -- hierarchy
  r := pg_temp.tupdate(a, t3, (select pg_temp.etag('task', version::text) from public.tasks where id = t3), jsonb_build_object('parent_id', t1));
  perform pg_temp.assert('moving_under_a_valid_parent_works_and_keeps_sort_order', r -> 'row' ->> 'parent_id' = t1::text and r -> 'row' ->> 'sort_order' = '8');
  r := pg_temp.tupdate(a, t1, (select pg_temp.etag('task', version::text) from public.tasks where id = t1), jsonb_build_object('parent_id', t3));
  perform pg_temp.assert('a_cycle_is_a_reference_error', pg_temp.err(r) = 'NXR02' and pg_temp.msg(r) = 'parent_id');
  r := pg_temp.tupdate(a, t1, (select pg_temp.etag('task', version::text) from public.tasks where id = t1), jsonb_build_object('parent_id', t1));
  perform pg_temp.assert('self_parent_is_a_reference_error', pg_temp.msg(r) = 'parent_id');
  r := pg_temp.tupdate(a, t3, (select pg_temp.etag('task', version::text) from public.tasks where id = t3), jsonb_build_object('parent_id', null));
  perform pg_temp.assert('moving_to_root_works', r -> 'row' -> 'parent_id' = 'null'::jsonb);
  r := pg_temp.tupdate(a, t3, pg_temp.etag('task', '1'), '{"title":"x"}');
  perform pg_temp.assert('task_stale_tag', pg_temp.msg(r) = 'stale_version');
  r := pg_temp.tupdate(b, t3, (select pg_temp.etag('task', version::text) from public.tasks where id = t3), '{"title":"x"}');
  perform pg_temp.assert('task_of_another_owner_is_not_found', pg_temp.msg(r) = 'not_found');
  r := pg_temp.tupdate(a, t3, (select pg_temp.etag('task', version::text) from public.tasks where id = t3), '{"title":"x"}', array[p1]);
  perform pg_temp.assert('task_outside_the_allow_list_is_not_found', pg_temp.msg(r) = 'not_found');
  perform pg_temp.assert('project_of_a_task_is_immutable_through_the_api', (select project_id from public.tasks where id = t3) = p2);

  -- ===== deletes =====
  r := pg_temp.pdelete(a, p2, (select pg_temp.etag('project', version::text) from public.projects where id = p2));
  perform pg_temp.assert('project_with_live_tasks_cannot_be_deleted', pg_temp.err(r) = 'NXR01' and pg_temp.msg(r) = 'resource_not_empty');
  r := pg_temp.tcreate(a, jsonb_build_object('project_id', p2, 'title', 'Új gyerek', 'parent_id', t1), 'tk11', 'tb11');
  perform pg_temp.assert('setup_live_child', r ->> 'replayed' = 'false');
  r := pg_temp.tdelete(a, t1, (select pg_temp.etag('task', version::text) from public.tasks where id = t1));
  perform pg_temp.assert('task_with_a_live_child_cannot_be_deleted', pg_temp.msg(r) = 'resource_not_empty');
  perform pg_temp.assert('refused_delete_changed_nothing', (select deleted_at is null from public.tasks where id = t1));
  update public.tasks set deleted_at = now() where parent_id = t1;
  r := pg_temp.tdelete(a, t1, pg_temp.etag('task', '1'));
  perform pg_temp.assert('delete_with_a_stale_tag_is_refused', pg_temp.msg(r) = 'stale_version');
  r := pg_temp.tdelete(a, t1, (select pg_temp.etag('task', version::text) from public.tasks where id = t1));
  perform pg_temp.assert('task_delete_succeeds', r = '{}'::jsonb and (select deleted_at is not null from public.tasks where id = t1));
  r := pg_temp.tdelete(a, t1, (select pg_temp.etag('task', version::text) from public.tasks where id = t1));
  perform pg_temp.assert('deleting_a_tombstone_is_not_found', pg_temp.msg(r) = 'not_found');
  perform pg_temp.assert('a_tombstone_is_permanent_and_stays_in_the_table', (select count(*) from public.tasks where id = t1) = 1);
  r := pg_temp.tupdate(a, t1, pg_temp.etag('task', '9'), '{"title":"revive"}');
  perform pg_temp.assert('a_tombstone_cannot_be_written', pg_temp.msg(r) = 'not_found');
  update public.tasks set deleted_at = now() where project_id = p2 and deleted_at is null;
  r := pg_temp.pdelete(a, p2, (select pg_temp.etag('project', version::text) from public.projects where id = p2));
  perform pg_temp.assert('empty_project_deletes_when_another_remains', r = '{}'::jsonb and (select deleted_at is not null from public.projects where id = p2));
  r := pg_temp.pdelete(a, p1, (select pg_temp.etag('project', version::text) from public.projects where id = p1), array[p2]);
  perform pg_temp.assert('delete_outside_the_allow_list_is_not_found', pg_temp.msg(r) = 'not_found');
  -- account a still has live projects from the idempotency cases above; remove them to reach the last one
  update public.projects set deleted_at = now() where owner_id = a and id <> p1 and deleted_at is null;
  r := pg_temp.pdelete(a, p1, (select pg_temp.etag('project', version::text) from public.projects where id = p1));
  perform pg_temp.assert('the_last_live_project_cannot_be_deleted', pg_temp.err(r) = 'NXR01' and pg_temp.msg(r) = 'last_project');
  perform pg_temp.assert('last_project_refusal_changed_nothing', (select deleted_at is null from public.projects where id = p1));

  -- ===== desktop interplay =====
  perform pg_temp.assert('every_api_write_advanced_change_seq_so_pull_can_see_it',
    (select count(*) from public.tasks where owner_id = a and change_seq > 0) = (select count(*) from public.tasks where owner_id = a));
  r := pg_temp.rpc(a, format('select public.nexora_sync_pull(%L, 0, 200)', dev));
  perform pg_temp.assert('the_desktop_pull_returns_api_written_rows',
    exists (select 1 from jsonb_array_elements(r -> 'changes') c where c ->> 'entity_type' = 'project' and c -> 'row' ->> 'id' = p1::text and c -> 'row' ->> 'name' = 'desktop edit')
    and exists (select 1 from jsonb_array_elements(r -> 'changes') c where c ->> 'entity_type' = 'task' and c -> 'row' ->> 'id' = t3::text));
  perform pg_temp.assert('the_desktop_pull_returns_the_api_tombstone',
    exists (select 1 from jsonb_array_elements(r -> 'changes') c where c ->> 'entity_type' = 'task' and c -> 'row' ->> 'id' = t1::text and c -> 'row' ->> 'deleted_at' is not null));

  -- ===== privileges =====
  r := pg_temp.w(a, format('select to_jsonb(count(*)) from nexora_rest.idempotency'));
  perform pg_temp.assert('runtime_role_cannot_read_the_idempotency_table', pg_temp.err(r) = '42501');
  r := pg_temp.w(a, format('insert into public.tasks (owner_id, project_id, title) values (%L, %L, ''direct'')', a, p1));
  perform pg_temp.assert('runtime_role_cannot_write_tables_directly', pg_temp.err(r) = '42501');
  r := pg_temp.rpc(a, format('select nexora_rest.task_delete(null::uuid[], %L, ''"x"'')', t3));
  perform pg_temp.assert('authenticated_cannot_call_the_write_functions', pg_temp.err(r) = '42501');
  r := pg_temp.rpc(null, format('select nexora_rest.task_delete(null::uuid[], %L, ''"x"'')', t3), false, 'anon');
  perform pg_temp.assert('anon_cannot_call_the_write_functions', pg_temp.err(r) = '42501');
  r := pg_temp.rpc(null, format('select nexora_rest.task_delete(null::uuid[], %L, ''"x"'')', t3), false, 'service_role');
  perform pg_temp.assert('service_role_cannot_call_the_write_functions', pg_temp.err(r) = '42501');
  perform pg_temp.assert('idempotency_table_has_rls_and_no_client_grants',
    (select relrowsecurity from pg_class where oid = 'nexora_rest.idempotency'::regclass)
    and not has_table_privilege('authenticated', 'nexora_rest.idempotency', 'select')
    and not has_table_privilege('nexora_api', 'nexora_rest.idempotency', 'select'));
  perform pg_temp.assert('execute_acl_of_the_write_functions_is_exact',
    not exists (
      (select p.oid::regprocedure::text fn, coalesce(a2.grantee::regrole::text, 'PUBLIC') g
         from pg_proc p, lateral aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a2
        where p.pronamespace = 'nexora_rest'::regnamespace and a2.privilege_type = 'EXECUTE'
          and p.proname ~ '^(project|task)_(create|update|delete)$'
       except select * from (values
          ('nexora_rest.project_create(uuid[],text,text,bytea,text,integer)', 'postgres'), ('nexora_rest.project_create(uuid[],text,text,bytea,text,integer)', 'nexora_api'),
          ('nexora_rest.project_update(uuid[],uuid,text,jsonb)', 'postgres'), ('nexora_rest.project_update(uuid[],uuid,text,jsonb)', 'nexora_api'),
          ('nexora_rest.project_delete(uuid[],uuid,text)', 'postgres'), ('nexora_rest.project_delete(uuid[],uuid,text)', 'nexora_api'),
          ('nexora_rest.task_create(uuid[],text,text,bytea,jsonb)', 'postgres'), ('nexora_rest.task_create(uuid[],text,text,bytea,jsonb)', 'nexora_api'),
          ('nexora_rest.task_update(uuid[],uuid,text,jsonb)', 'postgres'), ('nexora_rest.task_update(uuid[],uuid,text,jsonb)', 'nexora_api'),
          ('nexora_rest.task_delete(uuid[],uuid,text)', 'postgres'), ('nexora_rest.task_delete(uuid[],uuid,text)', 'nexora_api')) v(fn, g)))
    and (select count(*) from pg_proc where pronamespace = 'nexora_rest'::regnamespace and proname ~ '^(project|task)_(create|update|delete)$') = 6);
end $$;
select count(*) as passed from _r;
rollback;

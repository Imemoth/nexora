-- Organisation pilot (schema nexora_org): L1 suite. Rollback-only, synthetic data, final state (after S9).
-- Test ids follow the plan in docs/architecture/org-pilot.md (S, A, K, ST, R, X, N, P, C, I).
-- Every call goes through the public wrappers exactly like PostgREST: request.jwt.claims + SET ROLE authenticated.
begin;
\ir s2_helpers.sql

-- auth.users.email exists on Supabase; the local fixture stub has no such column (rolled back with the suite).
alter table auth.users add column if not exists email text;

-- A client request id: UUIDv7 whose timestamp is now() + off_ms.
create function pg_temp.rid(off_ms bigint default 0) returns uuid language sql volatile as $$
  select (lpad(to_hex((extract(epoch from now()) * 1000)::bigint + off_ms), 12, '0') || '7'
          || substr(md5(random()::text), 1, 3) || '8' || substr(md5(random()::text), 1, 15))::uuid $$;
-- Like pg_temp.rpc (PostgREST-style claims + SET ROLE authenticated), but also keeps the error DETAIL,
-- which PostgREST returns as "details" (NXG04 carries the current row there).
create function pg_temp.o(uid uuid, call text) returns jsonb language plpgsql as $$
declare r jsonb; d text;
begin
  perform set_config('request.jwt.claims', jsonb_build_object('role', 'authenticated', 'aud', 'authenticated',
    'is_anonymous', false, 'sub', uid)::text, true);
  set local role authenticated;
  begin
    execute 'select public.nexora_org_' || call into r;
  exception when others then
    get stacked diagnostics d = pg_exception_detail;
    r := jsonb_build_object('error', jsonb_build_object('sqlstate', sqlstate, 'message', sqlerrm, 'detail', d));
  end;
  reset role;
  perform set_config('request.jwt.claims', '', true);
  return r;
end $$;
create function pg_temp.ver(t uuid) returns bigint language sql as $$ select version from nexora_org.tasks where id = t $$;
create function pg_temp.mk(uid uuid, email text) returns void language sql as
$$ insert into auth.users (id, email) values (uid, email) $$;

do $$
declare
  hajni uuid := pg_temp.u('a1000000', 1); anna uuid := pg_temp.u('a1000000', 2); eva uuid := pg_temp.u('a1000000', 3);
  dani uuid := pg_temp.u('a1000000', 4); bela uuid := pg_temp.u('b1000000', 1); bori uuid := pg_temp.u('b1000000', 2);
  kivul uuid := pg_temp.u('c1000000', 1);
  org_a uuid; org_b uuid; p_old uuid; p_conf uuid; p_new uuid; p_beta uuid;
  t uuid[] := '{}'; t_root uuid; t_sub uuid; r jsonb; r2 jsonb; rq uuid; v bigint; n int; dev uuid := pg_temp.u('d1000000', 1);
  pp uuid := pg_temp.u('e1000000', 1); i int; k text;
begin
  perform pg_temp.mk(hajni, 'hajni-a@example.test'); perform pg_temp.mk(anna, 'anna-a@example.test');
  perform pg_temp.mk(eva, 'eva-a@example.test'); perform pg_temp.mk(dani, 'dani-a@example.test');
  perform pg_temp.mk(bela, 'bela-b@example.test'); perform pg_temp.mk(bori, 'bori-b@example.test');
  perform pg_temp.mk(kivul, 'kivul@example.test');

  -- ===== fixture: two organisations (operator setup), members through the admin RPC
  org_a := nexora_org.create_org('Alfa (teszt)', hajni);
  org_b := nexora_org.create_org('Béta (teszt)', bela);
  foreach k in array array['anna-a@example.test', 'eva-a@example.test', 'dani-a@example.test'] loop
    r := pg_temp.o(hajni, format('admin_member_add(%L, %L, ''member'', %L)', org_a, k, pg_temp.rid()));
    perform pg_temp.assert('fx_member_add ' || k, r -> 'member' ->> 'status' = 'active');
  end loop;
  r := pg_temp.o(bela, format('admin_member_add(%L, ''bori-b@example.test'', ''member'', %L)', org_b, pg_temp.rid()));
  perform pg_temp.assert('fx_member_add_b', r ? 'member');
  p_old := (pg_temp.o(hajni, format('admin_project_create(%L, ''Régi projekt'', %L)', org_a, pg_temp.rid())) -> 'project' ->> 'id')::uuid;
  p_conf := (pg_temp.o(hajni, format('admin_project_create(%L, ''Bérügyek 2027'', %L)', org_a, pg_temp.rid())) -> 'project' ->> 'id')::uuid;
  p_new := (pg_temp.o(hajni, format('admin_project_create(%L, ''Új projekt'', %L)', org_a, pg_temp.rid())) -> 'project' ->> 'id')::uuid;
  p_beta := (pg_temp.o(bela, format('admin_project_create(%L, ''Béta belső'', %L)', org_b, pg_temp.rid())) -> 'project' ->> 'id')::uuid;
  perform pg_temp.assert('fx_projects', p_old is not null and p_conf is not null and p_new is not null and p_beta is not null);
  -- the creating admin gets NO right
  perform pg_temp.assert('N_creator_no_right', nexora_org.project_role(hajni, p_old) is null
    and pg_temp.err(pg_temp.o(hajni, format('project_tasks(%L)', p_old))) = 'NXG01');
  perform pg_temp.o(hajni, format('admin_grant(%L, %L, ''editor'', %L)', p_old, eva, pg_temp.rid()));
  perform pg_temp.o(hajni, format('admin_grant(%L, %L, ''editor'', %L)', p_conf, eva, pg_temp.rid()));
  perform pg_temp.o(hajni, format('admin_grant(%L, %L, ''viewer'', %L)', p_old, dani, pg_temp.rid()));
  perform pg_temp.o(bela, format('admin_grant(%L, %L, ''editor'', %L)', p_beta, bori, pg_temp.rid()));
  -- Éva's old work: 5 tasks + 2 subtasks, then aged by 30 days (owner-level fixture edit)
  for i in 1..5 loop
    r := pg_temp.o(eva, format('task_create(%L, %L::jsonb, %L)', p_old, jsonb_build_object('title', 'Régi feladat ' || i), pg_temp.rid()));
    t := t || (r -> 'task' ->> 'id')::uuid;
  end loop;
  for i in 1..2 loop
    r := pg_temp.o(eva, format('task_create(%L, %L::jsonb, %L)', p_old, jsonb_build_object('title', 'Alfeladat ' || i, 'parent_id', t[1]), pg_temp.rid()));
    t := t || (r -> 'task' ->> 'id')::uuid;
  end loop;
  update nexora_org.tasks set created_at = now() - interval '30 days', updated_at = now() - interval '30 days' where project_id = p_old;
  perform pg_temp.assert('fx_old_tasks', (select count(*) from nexora_org.tasks where project_id = p_old) = 7);
  t_root := t[2]; t_sub := t[6];
  -- Anna's PERSONAL data (public schema, personal sync): 1 project, 3 tasks
  perform pg_temp.reg(anna, dev);
  perform pg_temp.c(anna, dev, 'project', pp, 'create', null, '{"name":"Anna saját"}');
  for i in 1..3 loop
    perform pg_temp.c(anna, dev, 'task', pg_temp.u('e2000000', i), 'create', null, jsonb_build_object('project_id', pp, 'title', 'Saját ' || i));
  end loop;

  -- ===== S: schema boundary
  foreach k in array array['organizations', 'org_members', 'projects', 'project_grants', 'tasks', 'audit', 'write_results'] loop
    perform pg_temp.assert('S1_no_select_authenticated ' || k, pg_temp.err(pg_temp.rpc(anna, format('select to_jsonb(x) from nexora_org.%I x limit 1', k))) = '42501');
    perform pg_temp.assert('S1_no_select_anon ' || k, pg_temp.err(pg_temp.rpc(null, format('select to_jsonb(x) from nexora_org.%I x limit 1', k), false, 'anon')) = '42501');
    perform pg_temp.assert('S1_no_table_privilege ' || k,
      not has_table_privilege('authenticated', 'nexora_org.' || k, 'select,insert,update,delete')
      and not has_table_privilege('anon', 'nexora_org.' || k, 'select,insert,update,delete')
      and not has_table_privilege('service_role', 'nexora_org.' || k, 'select,insert,update,delete')
      and not has_table_privilege('nexora_api', 'nexora_org.' || k, 'select,insert,update,delete'));
  end loop;
  perform pg_temp.assert('S1_direct_update_denied', pg_temp.err(pg_temp.rpc(eva, format('update nexora_org.tasks set title = ''x'' where id = %L returning 1', t_root))) = '42501');
  perform pg_temp.assert('S1_anon_wrapper_denied', pg_temp.err(pg_temp.rpc(null, format('select public.nexora_org_project_tasks(%L)', p_old), false, 'anon')) = '42501');
  perform pg_temp.assert('S1_unauthenticated', pg_temp.err(pg_temp.rpc(null, 'select public.nexora_org_my_orgs()')) = '28000');
  perform pg_temp.assert('S1_anonymous_user', pg_temp.err(pg_temp.rpc(anna, 'select public.nexora_org_my_orgs()', true)) = '42501');
  perform pg_temp.assert('S1_wrappers_invoker', not exists (select 1 from pg_proc where pronamespace = 'public'::regnamespace
    and proname like 'nexora\_org\_%' and (prosecdef or proconfig is distinct from array['search_path=""'])));
  perform pg_temp.assert('S1_wrappers_count', (select count(*) from pg_proc where pronamespace = 'public'::regnamespace and proname like 'nexora\_org\_%') = 20);
  -- exact EXECUTE ACL (the personal matrix in s2_auth_grants_test.sql leaves nexora_org_* to this check):
  -- every public wrapper and every nexora_org entry point is executable by its owner and authenticated only,
  -- nothing through PUBLIC; every other nexora_org function is owner-only.
  perform pg_temp.assert('S1_execute_acl_exact', not exists (
    select 1 from pg_proc p, lateral aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
     where a.privilege_type = 'EXECUTE'
       and ((p.pronamespace = 'public'::regnamespace and p.proname like 'nexora\_org\_%') or p.pronamespace = 'nexora_org'::regnamespace)
       and a.grantee <> p.proowner
       and not (a.grantee = 'authenticated'::regrole and p.prosecdef and p.pronamespace = 'nexora_org'::regnamespace)
       and not (a.grantee = 'authenticated'::regrole and p.pronamespace = 'public'::regnamespace))
    and (select count(*) from pg_proc p where p.pronamespace = 'nexora_org'::regnamespace
           and has_function_privilege('authenticated', p.oid, 'execute')) = 20);
  perform pg_temp.assert('S1_definers_search_path', not exists (select 1 from pg_proc where pronamespace = 'nexora_org'::regnamespace
    and prosecdef and proconfig is distinct from array['search_path=""']));
  perform pg_temp.assert('S1_operator_only', not has_function_privilege('authenticated', 'nexora_org.create_org(text,uuid)', 'execute')
    and not has_function_privilege('authenticated', 'nexora_org.purge_write_results()', 'execute')
    and not has_function_privilege('authenticated', 'nexora_org.project_role(uuid,uuid)', 'execute'));
  -- S2: integrity by keys
  begin insert into nexora_org.tasks (org_id, project_id, parent_id, title, created_by, updated_by)
          values (org_a, p_new, t_root, 'x', eva, eva); n := 0;
  exception when foreign_key_violation then n := 1; end;
  perform pg_temp.assert('S2_parent_other_project', n = 1);
  begin insert into nexora_org.project_grants (project_id, org_id, user_id, role, granted_by) values (p_old, org_a, bori, 'viewer', hajni); n := 0;
  exception when foreign_key_violation then n := 1; end;
  perform pg_temp.assert('S2_grant_other_org_member', n = 1);
  begin insert into nexora_org.project_grants (project_id, org_id, user_id, role, granted_by) values (p_beta, org_a, anna, 'viewer', hajni); n := 0;
  exception when foreign_key_violation then n := 1; end;
  perform pg_temp.assert('S2_grant_project_org_mismatch', n = 1);
  begin update nexora_org.tasks set assignee_id = bori where id = t_root; n := 0;
  exception when foreign_key_violation then n := 1; end;
  perform pg_temp.assert('S2_assignee_other_org', n = 1);
  r := pg_temp.o(eva, format('task_update(%L, %s, %L::jsonb, %L)', t[1], pg_temp.ver(t[1]), jsonb_build_object('parent_id', t[6]), pg_temp.rid()));
  perform pg_temp.assert('S2_cycle', pg_temp.err(r) = 'NXG07' and (select parent_id from nexora_org.tasks where id = t[1]) is null);
  -- S3: audit immutable, also for the table owner
  begin update nexora_org.audit set action = 'grant' where org_id = org_a; n := 0;
  exception when sqlstate 'NXG09' then n := 1; end;
  perform pg_temp.assert('S3_audit_no_update_owner', n = 1);
  begin delete from nexora_org.audit where org_id = org_a; n := 0;
  exception when sqlstate 'NXG09' then n := 1; end;
  perform pg_temp.assert('S3_audit_no_delete_owner', n = 1);

  -- ===== A: access to an EXISTING project with its old tasks
  perform pg_temp.assert('A2_before_grant_not_found', pg_temp.err(pg_temp.o(anna, format('project_tasks(%L)', p_old))) = 'NXG01'
    and pg_temp.err(pg_temp.o(anna, format('task(%L)', t_root))) = 'NXG01'
    and pg_temp.err(pg_temp.o(anna, format('task(%L)', gen_random_uuid()))) = 'NXG01'
    and pg_temp.msg(pg_temp.o(anna, format('task(%L)', t_root))) = pg_temp.msg(pg_temp.o(anna, format('task(%L)', gen_random_uuid()))));
  perform pg_temp.assert('A2_my_projects_empty', pg_temp.o(anna, format('my_projects(%L)', org_a)) = '[]'::jsonb);
  -- K1: assignment before access is refused (assignment never grants)
  r := pg_temp.o(eva, format('task_assign(%L, %s, %L, %L)', t_root, pg_temp.ver(t_root), anna, pg_temp.rid()));
  perform pg_temp.assert('K1_assign_without_access', pg_temp.err(r) = 'NXG03' and (select assignee_id from nexora_org.tasks where id = t_root) is null);
  n := (select count(*) from nexora_org.audit where org_id = org_a);
  r := pg_temp.o(hajni, format('admin_grant(%L, %L, ''editor'', %L)', p_old, anna, pg_temp.rid()));
  perform pg_temp.assert('A1_grant', r -> 'grant' ->> 'role' = 'editor' and (r ->> 'changed')::boolean);
  perform pg_temp.assert('A1_one_audit', (select count(*) from nexora_org.audit where org_id = org_a) = n + 1
    and exists (select 1 from nexora_org.audit where org_id = org_a and action = 'grant' and subject_user_id = anna and actor_id = hajni and project_id = p_old));
  r := pg_temp.o(anna, format('project_tasks(%L)', p_old));
  perform pg_temp.assert('A1_sees_old_tasks', jsonb_array_length(r -> 'tasks') = 7 and r -> 'project' ->> 'role' = 'editor'
    and (select bool_and((e ->> 'created_at')::timestamptz < now() - interval '29 days') from jsonb_array_elements(r -> 'tasks') e));
  perform pg_temp.assert('A1_my_projects', jsonb_array_length(pg_temp.o(anna, format('my_projects(%L)', org_a))) = 1);
  perform pg_temp.assert('A1_not_conf', pg_temp.err(pg_temp.o(anna, format('project_tasks(%L)', p_conf))) = 'NXG01');
  -- A3: viewer cannot write
  v := pg_temp.ver(t_root);
  r := pg_temp.o(dani, format('task_update(%L, %s, ''{"title":"Dani"}''::jsonb, %L)', t_root, v, pg_temp.rid()));
  perform pg_temp.assert('A3_viewer_write', pg_temp.err(r) = 'NXG02' and pg_temp.ver(t_root) = v);
  perform pg_temp.assert('A3_viewer_create', pg_temp.err(pg_temp.o(dani, format('task_create(%L, ''{"title":"x"}''::jsonb, %L)', p_old, pg_temp.rid()))) = 'NXG02');

  -- ===== K: assignment and "assigned to me"
  r := pg_temp.o(eva, format('task_assign(%L, %s, %L, %L)', t_root, pg_temp.ver(t_root), dani, pg_temp.rid()));
  perform pg_temp.assert('K2_assign_viewer', pg_temp.err(r) = 'NXG03');
  r2 := pg_temp.o(eva, format('task_assign(%L, %s, %L, %L)', t_root, pg_temp.ver(t_root), bori, pg_temp.rid()));
  perform pg_temp.assert('K3_assign_other_org_same_answer', pg_temp.err(r2) = 'NXG03' and pg_temp.msg(r2) = pg_temp.msg(r));
  r2 := pg_temp.o(eva, format('task_assign(%L, %s, %L, %L)', t_root, pg_temp.ver(t_root), gen_random_uuid(), pg_temp.rid()));
  perform pg_temp.assert('K3_assign_unknown_same_answer', pg_temp.err(r2) = 'NXG03');
  r := pg_temp.o(eva, format('task_assign(%L, %s, %L, %L)', t_root, pg_temp.ver(t_root), anna, pg_temp.rid()));
  perform pg_temp.assert('K4_assign_root', r -> 'task' ->> 'assignee_id' = anna::text and (r -> 'task' ->> 'assignee_has_access')::boolean);
  r := pg_temp.o(eva, format('task_assign(%L, %s, %L, %L)', t_sub, pg_temp.ver(t_sub), anna, pg_temp.rid()));
  perform pg_temp.assert('K4_assign_sub', r -> 'task' ->> 'assignee_id' = anna::text);
  r := pg_temp.o(anna, format('assigned_to_me(%L)', org_a));
  perform pg_temp.assert('K4_assigned_to_me', jsonb_array_length(r) = 2
    and (select array_agg((e ->> 'id')::uuid order by e ->> 'id') from jsonb_array_elements(r) e) = (select array_agg(x order by x::text) from unnest(array[t_root, t_sub]) x)
    and (select bool_and(e ->> 'project_name' = 'Régi projekt') from jsonb_array_elements(r) e));
  perform pg_temp.assert('K4_dani_empty', pg_temp.o(dani, 'assigned_to_me()') = '[]'::jsonb);
  -- K5: the admin without a right cannot assign (the project is not content-visible to her)
  r := pg_temp.o(hajni, format('task_assign(%L, %s, %L, %L)', t[3], pg_temp.ver(t[3]), eva, pg_temp.rid()));
  perform pg_temp.assert('K5_admin_no_right', pg_temp.err(r) = 'NXG01');
  -- K6: explicit editor right by self-grant, then assign
  r := pg_temp.o(hajni, format('admin_grant(%L, %L, ''editor'', %L)', p_old, hajni, pg_temp.rid()));
  perform pg_temp.assert('K6_self_grant_audit', exists (select 1 from nexora_org.audit where action = 'grant.self' and actor_id = hajni and subject_user_id = hajni and project_id = p_old));
  r := pg_temp.o(hajni, format('task_assign(%L, %s, %L, %L)', t[3], pg_temp.ver(t[3]), eva, pg_temp.rid()));
  perform pg_temp.assert('K6_admin_assigns_with_right', r -> 'task' ->> 'assignee_id' = eva::text);
  perform pg_temp.o(hajni, format('admin_revoke(%L, %L, %L)', p_old, hajni, pg_temp.rid()));
  perform pg_temp.assert('K6_revoke_self_audit', exists (select 1 from nexora_org.audit where action = 'revoke.self' and subject_user_id = hajni and project_id = p_old));

  -- ===== ST: status change by the assignee
  foreach k in array array['in_progress', 'done'] loop
    v := pg_temp.ver(t_root);
    r := pg_temp.o(anna, format('task_update(%L, %s, %L::jsonb, %L)', t_root, v, jsonb_build_object('status', k), pg_temp.rid()));
    perform pg_temp.assert('ST1_status ' || k, r -> 'task' ->> 'status' = k and pg_temp.ver(t_root) = v + 1 and (r ->> 'replayed')::boolean = false);
  end loop;
  perform pg_temp.assert('ST1_eva_sees', (pg_temp.o(eva, format('task(%L)', t_root)) -> 'task' ->> 'status') = 'done');
  v := pg_temp.ver(t_root);
  r := pg_temp.o(anna, format('task_update(%L, %s, ''{"status":"finished"}''::jsonb, %L)', t_root, v, pg_temp.rid()));
  perform pg_temp.assert('ST2_invalid_status', pg_temp.err(r) = 'NXG07' and pg_temp.ver(t_root) = v);
  r := pg_temp.o(anna, format('task_update(%L, %s, ''{"owner":"x"}''::jsonb, %L)', t_root, v, pg_temp.rid()));
  perform pg_temp.assert('ST2_unknown_field', pg_temp.err(r) = 'NXG07' and pg_temp.ver(t_root) = v);
  r := pg_temp.o(anna, format('task_update(%L, %s, ''{"sort_order":"abc"}''::jsonb, %L)', t_root, v, pg_temp.rid()));
  perform pg_temp.assert('ST2_bad_type', pg_temp.err(r) = 'NXG07' and pg_temp.ver(t_root) = v);
  perform pg_temp.o(anna, format('task_update(%L, %s, ''{"status":"open"}''::jsonb, %L)', t_root, v, pg_temp.rid()));

  -- ===== C: stale write -> conflict, nothing written, no merge (even for a different field)
  v := pg_temp.ver(t[4]);
  r := pg_temp.o(eva, format('task_update(%L, %s, ''{"notes":"Éva jegyzete"}''::jsonb, %L)', t[4], v, pg_temp.rid()));
  perform pg_temp.assert('C1_first_ok', r -> 'task' ->> 'notes' = 'Éva jegyzete');
  r := pg_temp.o(anna, format('task_update(%L, %s, ''{"status":"in_progress"}''::jsonb, %L)', t[4], v, pg_temp.rid()));
  perform pg_temp.assert('C1_second_stale', pg_temp.err(r) = 'NXG04' and pg_temp.ver(t[4]) = v + 1
    and (select status from nexora_org.tasks where id = t[4]) = 'open');
  perform pg_temp.assert('C1_stale_detail_is_current_row', ((r -> 'error' ->> 'detail')::jsonb ->> 'version') = (v + 1)::text
    and ((r -> 'error' ->> 'detail')::jsonb ->> 'notes') = 'Éva jegyzete');
  -- after reloading, the retry with the current version succeeds
  r := pg_temp.o(anna, format('task_update(%L, %s, ''{"status":"in_progress"}''::jsonb, %L)', t[4], v + 1, pg_temp.rid()));
  perform pg_temp.assert('C1_retry_after_reload', r -> 'task' ->> 'status' = 'in_progress' and r -> 'task' ->> 'notes' = 'Éva jegyzete');
  r := pg_temp.o(anna, format('task_assign(%L, %s, null, %L)', t[4], v, pg_temp.rid()));
  perform pg_temp.assert('C1_stale_assign', pg_temp.err(r) = 'NXG04');

  -- ===== I: lost response, replay, expiry
  rq := pg_temp.rid(); v := pg_temp.ver(t[5]);
  r := pg_temp.o(anna, format('task_update(%L, %s, ''{"priority":"high"}''::jsonb, %L)', t[5], v, rq));
  r2 := pg_temp.o(anna, format('task_update(%L, %s, ''{"priority":"high"}''::jsonb, %L)', t[5], v, rq));
  perform pg_temp.assert('I1_replay_same_result', (r2 ->> 'replayed')::boolean and r2 -> 'task' = r -> 'task' and pg_temp.ver(t[5]) = v + 1
    and (select count(*) from nexora_org.write_results where user_id = anna and request_id = rq) = 1);
  r2 := pg_temp.o(anna, format('task_update(%L, %s, ''{"priority":"low"}''::jsonb, %L)', t[5], v, rq));
  perform pg_temp.assert('I2_reuse', pg_temp.err(r2) = 'NXG05' and pg_temp.ver(t[5]) = v + 1);
  r2 := pg_temp.o(anna, format('task_assign(%L, %s, null, %L)', t[5], v, rq));
  perform pg_temp.assert('I2_reuse_other_fn', pg_temp.err(r2) = 'NXG05');
  -- the same id from ANOTHER user is a different request
  r2 := pg_temp.o(eva, format('task_update(%L, %s, ''{"priority":"high"}''::jsonb, %L)', t[5], v, rq));
  perform pg_temp.assert('I1_ids_per_user', pg_temp.err(r2) = 'NXG04');
  -- admin replay: one audit row only
  rq := pg_temp.rid(); n := (select count(*) from nexora_org.audit);
  perform pg_temp.o(hajni, format('admin_grant(%L, %L, ''viewer'', %L)', p_new, dani, rq));
  r := pg_temp.o(hajni, format('admin_grant(%L, %L, ''viewer'', %L)', p_new, dani, rq));
  perform pg_temp.assert('I1_admin_replay_one_audit', (r ->> 'replayed')::boolean and (select count(*) from nexora_org.audit) = n + 1);
  -- request id format and window
  perform pg_temp.assert('I_not_v7', pg_temp.err(pg_temp.o(anna, format('task_update(%L, %s, ''{"priority":"low"}''::jsonb, %L)', t[5], pg_temp.ver(t[5]), gen_random_uuid()))) = 'NXG07');
  perform pg_temp.assert('I_null_id', pg_temp.err(pg_temp.o(anna, format('task_update(%L, %s, ''{"priority":"low"}''::jsonb, null)', t[5], pg_temp.ver(t[5])))) = 'NXG07');
  perform pg_temp.assert('I_future_id', pg_temp.err(pg_temp.o(anna, format('task_update(%L, %s, ''{"priority":"low"}''::jsonb, %L)', t[5], pg_temp.ver(t[5]), pg_temp.rid(301000)))) = 'NXG07');
  perform pg_temp.assert('I_window_inside', pg_temp.err(pg_temp.o(anna, format('task_update(%L, %s, ''{"priority":"low"}''::jsonb, %L)', t[5], pg_temp.ver(t[5]), pg_temp.rid(-86399000)))) is null);
  v := pg_temp.ver(t[5]);
  perform pg_temp.assert('I6_expired', pg_temp.err(pg_temp.o(anna, format('task_update(%L, %s, ''{"priority":"medium"}''::jsonb, %L)', t[5], v, pg_temp.rid(-86401000)))) = 'NXG06'
    and pg_temp.ver(t[5]) = v);
  -- I6: an expired id is refused even if its stored result still existed (timestamp check first, nothing written)
  rq := pg_temp.rid(-86460000);
  insert into nexora_org.write_results (user_id, request_id, fn, request_hash, result, org_id, project_id, created_at)
  values (anna, rq, 'task_update', '\x00', '{"task":{}}', org_a, p_old, now() - interval '24 hours 1 minute');
  perform pg_temp.assert('I6_expired_with_stored_row', pg_temp.err(pg_temp.o(anna, format('task_update(%L, %s, ''{"priority":"medium"}''::jsonb, %L)', t[5], v, rq))) = 'NXG06');
  -- I7: purge, then a late retry: refused as expired, NOT executed as a new write
  insert into nexora_org.write_results (user_id, request_id, fn, request_hash, result, org_id, project_id, created_at)
  values (anna, pg_temp.rid(-90060000), 'task_update', '\x00', '{}', org_a, p_old, now() - interval '25 hours 1 minute'),
         (anna, pg_temp.rid(-89940000), 'task_update', '\x00', '{}', org_a, p_old, now() - interval '24 hours 59 minutes');
  n := nexora_org.purge_write_results();
  perform pg_temp.assert('I7_purge_only_older_than_25h', n = 1 and exists (select 1 from nexora_org.write_results where user_id = anna and request_id = rq)
    and exists (select 1 from nexora_org.write_results where created_at < now() - interval '24 hours 58 minutes'));
  -- the stored row of a request made 24h+ ago is gone after a purge at +25h; its late retry:
  delete from nexora_org.write_results where request_id = rq;   -- state after the purge
  n := (select count(*) from nexora_org.write_results where user_id = anna);
  r := pg_temp.o(anna, format('task_update(%L, %s, ''{"priority":"medium"}''::jsonb, %L)', t[5], v, rq));
  perform pg_temp.assert('I7_late_retry_not_new_write', pg_temp.err(r) = 'NXG06' and pg_temp.ver(t[5]) = v
    and (select count(*) from nexora_org.write_results where user_id = anna) = n);
  -- I8: invariant that makes the purge safe: every stored id was accepted within [created_at - 24h, created_at + 5 min]
  perform pg_temp.assert('I8_stored_ids_in_window', not exists (
    select 1 from nexora_org.write_results w
     where w.created_at > now() - interval '1 hour'   -- rows written by real calls in this suite
       and (to_timestamp((('x' || substr(replace(w.request_id::text, '-', ''), 1, 12))::bit(48)::bigint) / 1000.0) < w.created_at - interval '24 hours'
         or to_timestamp((('x' || substr(replace(w.request_id::text, '-', ''), 1, 12))::bit(48)::bigint) / 1000.0) > w.created_at + interval '5 minutes')));

  -- ===== N: self-grant on ANOTHER, confidential project; admin metadata without content
  r := pg_temp.o(hajni, format('admin_projects(%L)', org_a));
  perform pg_temp.assert('N2_admin_projects_names_and_grants', jsonb_array_length(r) = 3
    and (select bool_and(e ? 'name' and e ? 'grants') from jsonb_array_elements(r) e));
  perform pg_temp.assert('N2_admin_projects_no_content_keys', (select bool_and(not (e ?| array['tasks', 'task_count', 'tasks_count', 'last_activity', 'updated_at', 'open_count']))
    from jsonb_array_elements(r) e)
    and (select array_agg(distinct k2 order by k2) from jsonb_array_elements(r) e, jsonb_object_keys(e) k2) = array['created_at', 'grants', 'id', 'is_archived', 'name', 'version']);
  r := pg_temp.o(hajni, format('admin_access_of(%L, %L)', org_a, anna));
  perform pg_temp.assert('N2_access_of_anna', jsonb_array_length(r -> 'projects') = 3
    and (select e ->> 'role' from jsonb_array_elements(r -> 'projects') e where e ->> 'name' = 'Régi projekt') = 'editor'
    and (select e ->> 'source' from jsonb_array_elements(r -> 'projects') e where e ->> 'name' = 'Régi projekt') = 'direct'
    and (select e ->> 'role' from jsonb_array_elements(r -> 'projects') e where e ->> 'name' = 'Bérügyek 2027') is null
    and (select bool_and(not (e ? 'tasks' or e ? 'task_count')) from jsonb_array_elements(r -> 'projects') e));
  perform pg_temp.assert('N2_member_cannot_admin', pg_temp.err(pg_temp.o(anna, format('admin_projects(%L)', org_a))) = 'NXG01'
    and pg_temp.err(pg_temp.o(anna, format('admin_audit(%L)', org_a))) = 'NXG01'
    and pg_temp.err(pg_temp.o(anna, format('admin_grant(%L, %L, ''editor'', %L)', p_conf, anna, pg_temp.rid()))) = 'NXG01');
  perform pg_temp.assert('N1_before_no_content', pg_temp.err(pg_temp.o(hajni, format('project_tasks(%L)', p_conf))) = 'NXG01');
  rq := pg_temp.rid();
  r := pg_temp.o(hajni, format('admin_grant(%L, %L, ''viewer'', %L)', p_conf, hajni, rq));
  perform pg_temp.assert('N1_self_grant', r -> 'grant' ->> 'role' = 'viewer' and (r -> 'grant' ->> 'self_granted')::boolean);
  perform pg_temp.assert('N1_self_grant_audit', exists (select 1 from nexora_org.audit where action = 'grant.self' and project_id = p_conf
    and actor_id = hajni and subject_user_id = hajni and after ->> 'role' = 'viewer' and request_id = rq));
  perform pg_temp.assert('N1_reads_now', jsonb_typeof(pg_temp.o(hajni, format('project_tasks(%L)', p_conf)) -> 'tasks') = 'array');
  r := pg_temp.o(eva, format('project_access(%L)', p_conf));
  perform pg_temp.assert('N1_visible_to_project_members', (select (e ->> 'self_granted')::boolean from jsonb_array_elements(r) e where (e ->> 'user_id')::uuid = hajni));
  perform pg_temp.assert('N1_audit_listed', exists (select 1 from jsonb_array_elements(pg_temp.o(hajni, format('admin_audit(%L)', org_a))) e
    where e ->> 'action' = 'grant.self' and (e ->> 'project_id')::uuid = p_conf));
  perform pg_temp.assert('N1_viewer_cannot_write', pg_temp.err(pg_temp.o(hajni, format('task_create(%L, ''{"title":"x"}''::jsonb, %L)', p_conf, pg_temp.rid()))) = 'NXG02');
  -- N3: the admin cannot hide her own self-grant
  perform pg_temp.assert('N3_no_audit_write_path', not exists (select 1 from pg_proc where pronamespace = 'nexora_org'::regnamespace
    and has_function_privilege('authenticated', oid, 'execute') and prosrc ilike '%delete from nexora_org.audit%'));
  perform pg_temp.assert('N3_audit_from_client_denied', pg_temp.err(pg_temp.rpc(hajni, format('delete from nexora_org.audit where org_id = %L returning 1', org_a))) = '42501');

  -- ===== X: the other organisation
  perform pg_temp.assert('X1_my_orgs_only_b', (select array_agg(e ->> 'name') from jsonb_array_elements(pg_temp.o(bori, 'my_orgs()')) e) = array['Béta (teszt)']);
  perform pg_temp.assert('X1_read_a', pg_temp.err(pg_temp.o(bori, format('project_tasks(%L)', p_old))) = 'NXG01'
    and pg_temp.err(pg_temp.o(bori, format('task(%L)', t_root))) = 'NXG01'
    and pg_temp.o(bori, format('my_projects(%L)', org_a)) = '[]'::jsonb
    and pg_temp.err(pg_temp.o(bori, format('project_access(%L)', p_old))) = 'NXG01'
    and pg_temp.o(bori, format('assigned_to_me(%L)', org_a)) = '[]'::jsonb);
  perform pg_temp.assert('X1_write_a', pg_temp.err(pg_temp.o(bori, format('task_update(%L, %s, ''{"title":"B"}''::jsonb, %L)', t_root, pg_temp.ver(t_root), pg_temp.rid()))) = 'NXG01'
    and pg_temp.err(pg_temp.o(bori, format('task_create(%L, ''{"title":"B"}''::jsonb, %L)', p_old, pg_temp.rid()))) = 'NXG01');
  perform pg_temp.assert('X2_admin_b_on_a', pg_temp.err(pg_temp.o(bela, format('admin_grant(%L, %L, ''editor'', %L)', p_old, bela, pg_temp.rid()))) = 'NXG01'
    and pg_temp.err(pg_temp.o(bela, format('admin_projects(%L)', org_a))) = 'NXG01'
    and pg_temp.err(pg_temp.o(bela, format('admin_audit(%L)', org_a))) = 'NXG01'
    and pg_temp.err(pg_temp.o(bela, format('admin_access_of(%L, %L)', org_a, anna))) = 'NXG01'
    and pg_temp.err(pg_temp.o(bela, format('admin_member_update(%L, %L, null, ''suspended'', %L)', org_a, anna, pg_temp.rid()))) = 'NXG01');
  perform pg_temp.assert('X2_admin_b_grants_a_member', pg_temp.err(pg_temp.o(bela, format('admin_grant(%L, %L, ''viewer'', %L)', p_beta, anna, pg_temp.rid()))) = 'NXG07');
  perform pg_temp.assert('X2_b_audit_clean', not exists (select 1 from nexora_org.audit where org_id = org_b and (project_id in (p_old, p_conf, p_new) or subject_user_id in (anna, eva, dani, hajni))));
  perform pg_temp.assert('X3_outsider', pg_temp.o(kivul, 'my_orgs()') = '[]'::jsonb
    and pg_temp.err(pg_temp.o(kivul, format('project_tasks(%L)', p_old))) = 'NXG01'
    and pg_temp.o(kivul, 'assigned_to_me()') = '[]'::jsonb);

  -- ===== R: revocation (assignments stay, no silent change)
  r := pg_temp.o(hajni, format('admin_revoke_preview(%L, %L)', p_old, anna));
  perform pg_temp.assert('R_preview_yes_no_only', r = jsonb_build_object('role', 'editor', 'has_open_assignment', true));
  v := pg_temp.ver(t_root);
  rq := pg_temp.rid();
  r := pg_temp.o(anna, format('task_update(%L, %s, ''{"title":"Anna előtte"}''::jsonb, %L)', t_root, v, rq));   -- stored before revocation
  perform pg_temp.assert('R_pre_write_ok', r -> 'task' ->> 'title' = 'Anna előtte');
  v := pg_temp.ver(t_root);
  r := pg_temp.o(hajni, format('admin_revoke(%L, %L, %L)', p_old, anna, pg_temp.rid()));
  perform pg_temp.assert('R_revoked', (r ->> 'revoked')::boolean
    and exists (select 1 from nexora_org.audit where action = 'revoke' and subject_user_id = anna and project_id = p_old and after = '{"has_open_assignment": true}'));
  perform pg_temp.assert('R1_next_read_not_found', pg_temp.err(pg_temp.o(anna, format('project_tasks(%L)', p_old))) = 'NXG01'
    and pg_temp.err(pg_temp.o(anna, format('task(%L)', t_root))) = 'NXG01');
  r := pg_temp.o(anna, format('task_update(%L, %s, ''{"status":"review"}''::jsonb, %L)', t_root, v, pg_temp.rid()));
  perform pg_temp.assert('R2_write_after_revoke', pg_temp.err(r) = 'NXG01' and pg_temp.ver(t_root) = v);
  -- the stored answer of the earlier write is NOT handed out any more
  r := pg_temp.o(anna, format('task_update(%L, %s, ''{"title":"Anna előtte"}''::jsonb, %L)', t_root, v - 1, rq));
  perform pg_temp.assert('R2_no_stored_answer_after_revoke', pg_temp.err(r) = 'NXG01' and not (r ? 'task'));
  perform pg_temp.assert('R3_assigned_to_me_empty', pg_temp.o(anna, format('assigned_to_me(%L)', org_a)) = '[]'::jsonb);
  r := pg_temp.o(eva, format('task(%L)', t_root));
  perform pg_temp.assert('R3_assignment_kept_and_flagged', r -> 'task' ->> 'assignee_id' = anna::text
    and (r -> 'task' ->> 'assignee_has_access')::boolean = false and pg_temp.ver(t_root) = v);
  -- R4: demotion editor -> viewer
  perform pg_temp.o(hajni, format('admin_grant(%L, %L, ''viewer'', %L)', p_old, anna, pg_temp.rid()));
  perform pg_temp.assert('R4_viewer_sees_cannot_write', jsonb_array_length(pg_temp.o(anna, format('assigned_to_me(%L)', org_a))) = 2
    and pg_temp.err(pg_temp.o(anna, format('task_update(%L, %s, ''{"status":"review"}''::jsonb, %L)', t_root, pg_temp.ver(t_root), pg_temp.rid()))) = 'NXG02'
    and (pg_temp.o(eva, format('task(%L)', t_root)) -> 'task' ->> 'assignee_has_access')::boolean = false);
  -- R6: restoring the right restores visibility without moving data
  perform pg_temp.o(hajni, format('admin_grant(%L, %L, ''editor'', %L)', p_old, anna, pg_temp.rid()));
  perform pg_temp.assert('R6_restored', jsonb_array_length(pg_temp.o(anna, format('assigned_to_me(%L)', org_a))) = 2
    and (pg_temp.o(eva, format('task(%L)', t_root)) -> 'task' ->> 'assignee_has_access')::boolean and pg_temp.ver(t_root) = v);
  -- R5: suspension of the member
  perform pg_temp.o(hajni, format('admin_member_update(%L, %L, null, ''suspended'', %L)', org_a, anna, pg_temp.rid()));
  perform pg_temp.assert('R5_suspended_sees_nothing', pg_temp.err(pg_temp.o(anna, format('project_tasks(%L)', p_old))) = 'NXG01'
    and pg_temp.o(anna, 'my_orgs()') = '[]'::jsonb and pg_temp.o(anna, 'assigned_to_me()') = '[]'::jsonb
    and exists (select 1 from nexora_org.project_grants where user_id = anna and project_id = p_old));
  perform pg_temp.assert('R5_cannot_assign_suspended', pg_temp.err(pg_temp.o(eva, format('task_assign(%L, %s, %L, %L)', t[5], pg_temp.ver(t[5]), anna, pg_temp.rid()))) = 'NXG03');
  perform pg_temp.assert('R5_cannot_grant_suspended', pg_temp.err(pg_temp.o(hajni, format('admin_grant(%L, %L, ''viewer'', %L)', p_new, anna, pg_temp.rid()))) = 'NXG07');
  perform pg_temp.o(hajni, format('admin_member_update(%L, %L, null, ''active'', %L)', org_a, anna, pg_temp.rid()));
  perform pg_temp.assert('R5_reactivated', jsonb_array_length(pg_temp.o(anna, format('assigned_to_me(%L)', org_a))) = 2);
  perform pg_temp.assert('R5_last_admin', pg_temp.err(pg_temp.o(hajni, format('admin_member_update(%L, %L, null, ''suspended'', %L)', org_a, hajni, pg_temp.rid()))) = 'NXG08'
    and pg_temp.err(pg_temp.o(hajni, format('admin_member_update(%L, %L, ''member'', null, %L)', org_a, hajni, pg_temp.rid()))) = 'NXG08'
    and nexora_org.is_admin(hajni, org_a));
  -- a suspended admin is not an admin
  perform pg_temp.o(hajni, format('admin_member_update(%L, %L, ''admin'', null, %L)', org_a, eva, pg_temp.rid()));
  perform pg_temp.o(eva, format('admin_member_update(%L, %L, null, ''suspended'', %L)', org_a, hajni, pg_temp.rid()));
  perform pg_temp.assert('R5_suspended_admin', pg_temp.err(pg_temp.o(hajni, format('admin_projects(%L)', org_a))) = 'NXG01');
  perform pg_temp.o(eva, format('admin_member_update(%L, %L, null, ''active'', %L)', org_a, hajni, pg_temp.rid()));
  -- archived project is read-only
  r := pg_temp.o(hajni, format('admin_project_update(%L, %s, ''{"is_archived":true}''::jsonb, %L)', p_new,
       (select version from nexora_org.projects where id = p_new), pg_temp.rid()));
  perform pg_temp.o(hajni, format('admin_grant(%L, %L, ''editor'', %L)', p_new, eva, pg_temp.rid()));
  perform pg_temp.assert('R_archived_read_only', (r -> 'project' ->> 'is_archived')::boolean
    and pg_temp.err(pg_temp.o(eva, format('task_create(%L, ''{"title":"x"}''::jsonb, %L)', p_new, pg_temp.rid()))) = 'NXG10');

  -- ===== P: the personal side never sees company data, and is untouched
  r := pg_temp.rpc(anna, format('select public.nexora_sync_pull(%L, 0, 500)', dev));
  perform pg_temp.assert('P1_personal_pull_only_personal', jsonb_array_length(r -> 'changes') = 4
    and (select bool_and((c -> 'row' ->> 'id')::uuid in (pp, pg_temp.u('e2000000', 1), pg_temp.u('e2000000', 2), pg_temp.u('e2000000', 3)))
           from jsonb_array_elements(r -> 'changes') c)
    and not exists (select 1 from jsonb_array_elements(r -> 'changes') c, nexora_org.tasks t where (c -> 'row' ->> 'id')::uuid = t.id)
    and not exists (select 1 from jsonb_array_elements(r -> 'changes') c, nexora_org.projects p where (c -> 'row' ->> 'id')::uuid = p.id));
  perform pg_temp.assert('P1_no_company_rows_in_public', not exists (select 1 from public.tasks pt join nexora_org.tasks t on t.id = pt.id)
    and not exists (select 1 from public.projects pp2 join nexora_org.projects p on p.id = pp2.id));
  perform pg_temp.assert('P2_personal_functions_do_not_reference_org', not exists (
    select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where (n.nspname in ('nexora_private', 'nexora_rest') or (n.nspname = 'public' and p.proname not like 'nexora\_org\_%'))
       and p.prosrc ilike '%nexora_org%'));
  perform pg_temp.assert('P4_rest_role_no_access', not has_schema_privilege('nexora_api', 'nexora_org', 'usage')
    and not exists (select 1 from pg_proc where pronamespace = 'nexora_org'::regnamespace and has_function_privilege('nexora_api', oid, 'execute') and prosecdef)
    and not exists (select 1 from pg_proc where pronamespace = 'public'::regnamespace and proname like 'nexora\_org\_%'
                     and has_function_privilege('anon', oid, 'execute')));
  -- P5: project_members stays inert: a row there gives no personal and no company access
  insert into public.project_members (project_id, user_id, role) values (pp, eva, 'editor');
  perform pg_temp.assert('P5_project_members_inert', pg_temp.err(pg_temp.rpc(eva, 'select count(*) from public.project_members')) = '42501'
    and pg_temp.o(eva, 'assigned_to_me()') is not null
    and not exists (select 1 from jsonb_array_elements(pg_temp.o(eva, format('my_projects(%L)', org_a))) e where (e ->> 'id')::uuid = pp));

  raise notice 'assertions=%', (select count(*) from _r);
end $$;

select 'Org pilot suite: ' || count(*) || ' assertions passed' from _r;
rollback;

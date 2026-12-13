-- REST API v1: integration-token table, token lookup and the narrow runtime role `nexora_api`. Rollback-only.
-- Final-state suite (runs after S9). All data is synthetic.
begin;
\ir s2_helpers.sql

-- Runs one statement as the API runtime role, optionally switching to `authenticated` with JWT claims exactly like the API
-- does for one request. Returns jsonb or {"error": ...}. SET SESSION AUTHORIZATION (not SET ROLE) simulates a real login of
-- nexora_api: PostgreSQL checks SET ROLE against the SESSION user, so a superuser session would be allowed to become any role
-- and the "cannot become service_role" checks below would prove nothing.
create function pg_temp.as_api(stmt text, switch_to_user uuid default null) returns jsonb language plpgsql as $$
declare r jsonb;
begin
  execute 'set local session authorization nexora_api';
  begin
    if switch_to_user is not null then
      perform set_config('request.jwt.claims',
        jsonb_build_object('sub', switch_to_user, 'role', 'authenticated')::text, true);
      execute 'set local role authenticated';
    end if;
    execute stmt into r;
  exception when others then
    r := jsonb_build_object('error', jsonb_build_object('sqlstate', sqlstate, 'message', sqlerrm));
  end;
  reset role;
  reset session authorization;
  perform set_config('request.jwt.claims', '', true);
  return r;
end $$;

do $$
declare
  a uuid := pg_temp.u('aaaaaaaa', 1); b uuid := pg_temp.u('bbbbbbbb', 1); anon_u uuid := pg_temp.u('cccccccc', 1);
  pa uuid := pg_temp.u('e0000000', 1); pb uuid := pg_temp.u('e0000000', 2);
  ha bytea := sha256('synthetic-token-a'::bytea); r jsonb; tid uuid; cid uuid := pg_temp.u('f0000000', 1);
begin
  perform pg_temp.mkuser(a); perform pg_temp.mkuser(b);
  insert into auth.users(id, is_anonymous) values (anon_u, true);
  insert into public.projects(id, owner_id, name) values (pa, a, 'A project'), (pb, b, 'B project');

  -- the role exists, cannot log in without an explicit local ALTER ROLE, and is not a superuser
  perform pg_temp.assert('runtime_role_exists_and_is_unprivileged',
    exists (select 1 from pg_roles where rolname = 'nexora_api' and not rolsuper and not rolbypassrls and not rolcreaterole and not rolcreatedb));
  perform pg_temp.assert('runtime_role_does_not_inherit_authenticated',
    exists (select 1 from pg_auth_members m join pg_roles g on g.oid = m.roleid join pg_roles u on u.oid = m.member
            where g.rolname = 'authenticated' and u.rolname = 'nexora_api' and m.set_option and not m.inherit_option));

  -- no direct table access for the runtime role
  r := pg_temp.as_api('select to_jsonb(count(*)) from public.projects');
  perform pg_temp.assert('runtime_role_cannot_read_projects_directly', pg_temp.err(r) = '42501');
  r := pg_temp.as_api('select to_jsonb(count(*)) from public.tasks');
  perform pg_temp.assert('runtime_role_cannot_read_tasks_directly', pg_temp.err(r) = '42501');
  r := pg_temp.as_api('select to_jsonb(count(*)) from nexora_rest.tokens');
  perform pg_temp.assert('runtime_role_cannot_read_token_table', pg_temp.err(r) = '42501');
  r := pg_temp.as_api('select nexora_rest.register_token(gen_random_uuid(), null, ''x'', array[''tasks:read''], null, now() + interval ''1 day'', sha256(''q''::bytea))');
  perform pg_temp.assert('runtime_role_cannot_register_tokens', pg_temp.err(r) = '42501');
  r := pg_temp.as_api('select nexora_rest.revoke_token(gen_random_uuid())');
  perform pg_temp.assert('runtime_role_cannot_revoke_tokens', pg_temp.err(r) = '42501');

  -- but it can become `authenticated` for one request, and only that role (RLS then limits to the claimed owner)
  r := pg_temp.as_api('select to_jsonb(count(*)) from public.projects', a);
  perform pg_temp.assert('as_authenticated_sees_only_own_projects', r = '1'::jsonb);
  r := pg_temp.as_api('select to_jsonb(count(*)) from public.projects where id = ' || quote_literal(pb), a);
  perform pg_temp.assert('as_authenticated_cannot_see_other_owners_project', r = '0'::jsonb);
  r := pg_temp.as_api('set local role service_role; select 1');
  perform pg_temp.assert('runtime_role_cannot_become_service_role', pg_temp.err(r) is not null);
  r := pg_temp.as_api('set local role postgres; select 1');
  perform pg_temp.assert('runtime_role_cannot_become_postgres', pg_temp.err(r) is not null);

  -- token registration (admin / owner path only) and lookup
  tid := nexora_rest.register_token(a, cid, 'Make scenario', array['tasks:read','projects:read'], null,
                                           now() + interval '30 days', ha) ;
  perform pg_temp.assert('register_returns_token_id', tid is not null);
  r := pg_temp.as_api(format('select to_jsonb(t) from nexora_rest.token_lookup(%L) t', ha));
  perform pg_temp.assert('lookup_returns_owner_client_and_scopes',
    r ->> 'owner_id' = a::text and r ->> 'client_id' = cid::text and r ->> 'token_id' = tid::text
    and r -> 'scopes' = '["tasks:read","projects:read"]'::jsonb and r -> 'project_ids' = 'null'::jsonb);
  perform pg_temp.assert('lookup_never_returns_the_hash', not (r ? 'token_hash'));
  r := pg_temp.as_api(format('select to_jsonb(t) from nexora_rest.token_lookup(%L) t', sha256('unknown'::bytea)));
  perform pg_temp.assert('lookup_unknown_token_returns_nothing', r is null);

  -- expiry, revocation, anonymous owner
  perform nexora_rest.register_token(a, null, 'expired', array['tasks:read'], null, now() - interval '1 second', sha256('expired'::bytea));
  r := pg_temp.as_api(format('select to_jsonb(t) from nexora_rest.token_lookup(%L) t', sha256('expired'::bytea)));
  perform pg_temp.assert('lookup_expired_token_returns_nothing', r is null);
  perform nexora_rest.revoke_token(tid);
  r := pg_temp.as_api(format('select to_jsonb(t) from nexora_rest.token_lookup(%L) t', ha));
  perform pg_temp.assert('lookup_revoked_token_returns_nothing', r is null);
  perform nexora_rest.register_token(anon_u, null, 'anon', array['tasks:read'], null, now() + interval '1 day', sha256('anon'::bytea));
  r := pg_temp.as_api(format('select to_jsonb(t) from nexora_rest.token_lookup(%L) t', sha256('anon'::bytea)));
  perform pg_temp.assert('lookup_anonymous_owner_returns_nothing', r is null);

  -- rotation keeps the stable client id; project allow-list is returned as given
  perform nexora_rest.register_token(a, cid, 'Make scenario (rotated)', array['projects:read'], array[pa],
                                            now() + interval '30 days', sha256('rotated'::bytea));
  r := pg_temp.as_api(format('select to_jsonb(t) from nexora_rest.token_lookup(%L) t', sha256('rotated'::bytea)));
  perform pg_temp.assert('rotated_token_keeps_client_id_and_allow_list',
    r ->> 'client_id' = cid::text and r -> 'project_ids' = jsonb_build_array(pa));

  -- constraints
  r := pg_temp.rpc(null, format('select to_jsonb(nexora_rest.register_token(%L, null, ''bad'', array[''admin:all''], null, now() + interval ''1 day'', sha256(''s1''::bytea)))', a), false, 'postgres');
  perform pg_temp.assert('unknown_scope_rejected', pg_temp.err(r) = '23514');
  r := pg_temp.rpc(null, format('select to_jsonb(nexora_rest.register_token(%L, null, ''bad'', array[]::text[], null, now() + interval ''1 day'', sha256(''s2''::bytea)))', a), false, 'postgres');
  perform pg_temp.assert('empty_scopes_rejected', pg_temp.err(r) = '23514');
  r := pg_temp.rpc(null, format('select to_jsonb(nexora_rest.register_token(%L, null, ''bad'', array[''tasks:read''], null, now() + interval ''1 day'', ''\x0102''::bytea))', a), false, 'postgres');
  perform pg_temp.assert('short_hash_rejected', pg_temp.err(r) = '23514');
  r := pg_temp.rpc(null, format('select to_jsonb(nexora_rest.register_token(%L, null, ''dup'', array[''tasks:read''], null, now() + interval ''1 day'', sha256(''rotated''::bytea)))', a), false, 'postgres');
  perform pg_temp.assert('duplicate_hash_rejected', pg_temp.err(r) = '23505');
  r := pg_temp.rpc(null, format('select to_jsonb(nexora_rest.register_token(%L, null, ''   '', array[''tasks:read''], null, now() + interval ''1 day'', sha256(''s3''::bytea)))', a), false, 'postgres');
  perform pg_temp.assert('blank_name_rejected', pg_temp.err(r) = '23514');

  -- other roles: no table access and no execute on the token functions
  r := pg_temp.rpc(a, 'select to_jsonb(count(*)) from nexora_rest.tokens');
  perform pg_temp.assert('authenticated_cannot_read_token_table', pg_temp.err(r) = '42501');
  r := pg_temp.rpc(a, format('select to_jsonb(t) from nexora_rest.token_lookup(%L) t', ha));
  perform pg_temp.assert('authenticated_cannot_call_lookup', pg_temp.err(r) = '42501');
  r := pg_temp.rpc(a, format('select nexora_rest.register_token(%L, null, ''x'', array[''tasks:read''], null, now() + interval ''1 day'', sha256(''s4''::bytea))', a));
  perform pg_temp.assert('authenticated_cannot_register_tokens', pg_temp.err(r) = '42501');
  r := pg_temp.rpc(null, format('select to_jsonb(t) from nexora_rest.token_lookup(%L) t', ha), false, 'anon');
  perform pg_temp.assert('anon_cannot_call_lookup', pg_temp.err(r) = '42501');
  r := pg_temp.rpc(null, format('select to_jsonb(t) from nexora_rest.token_lookup(%L) t', ha), false, 'service_role');
  perform pg_temp.assert('service_role_cannot_call_lookup', pg_temp.err(r) = '42501');

  perform pg_temp.assert('token_table_has_rls_enabled',
    (select relrowsecurity from pg_class where oid = 'nexora_rest.tokens'::regclass));
  -- exact EXECUTE matrix of the token functions: owner everywhere, the runtime role only on the lookup, nobody else
  perform pg_temp.assert('execute_acl_of_nexora_rest_is_exact',
    not exists (
      (select p.oid::regprocedure::text fn, coalesce(a2.grantee::regrole::text, 'PUBLIC') g
         from pg_proc p, lateral aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a2
        where p.pronamespace = 'nexora_rest'::regnamespace and a2.privilege_type = 'EXECUTE'
          and p.proname in ('register_token', 'revoke_token', 'token_lookup')   -- the write functions are pinned in api_writes_test.sql
       except select * from (values
          ('nexora_rest.register_token(uuid,uuid,text,text[],uuid[],timestamp with time zone,bytea)', 'postgres'),
          ('nexora_rest.revoke_token(uuid)', 'postgres'),
          ('nexora_rest.token_lookup(bytea)', 'postgres'),
          ('nexora_rest.token_lookup(bytea)', 'nexora_api')) v(fn, g))));
  perform pg_temp.assert('only_the_runtime_role_may_use_the_schema',
    not has_schema_privilege('authenticated', 'nexora_rest', 'USAGE') and not has_schema_privilege('anon', 'nexora_rest', 'USAGE')
    and not has_schema_privilege('service_role', 'nexora_rest', 'USAGE') and has_schema_privilege('nexora_api', 'nexora_rest', 'USAGE'));
end $$;
select count(*) as passed from _r;
rollback;

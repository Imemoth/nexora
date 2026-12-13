-- REST API v1 (docs/api/rest-v1/Nexora-REST-API-v1-terv.md, sections 5 and 8), step 1: the access foundation.
--   1. nexora_rest.tokens: revocable integration tokens (Nexora opaque token, only a SHA-256 digest is stored).
--   2. nexora_rest.register_token / revoke_token: admin-side only; no client role can execute them. The secret is
--      generated outside the database (the database never sees the plaintext token).
--   3. nexora_rest.token_lookup(digest): the single read path the API runtime uses to resolve a token to an owner,
--      a stable integration id, the granted scopes and an optional project allow-list. Expired, revoked and
--      anonymous-owner tokens return nothing.
--   4. role nexora_api: the API runtime role. No table privileges, no inherited privileges. It may execute the lookup and may
--      `SET ROLE authenticated` for one request (claims set by the API from the verified identity), after which the normal
--      owner RLS and the S9 no-direct-write grants apply. It cannot become service_role or postgres.
-- Everything lives in its own schema `nexora_rest`, so the synchronization schemas (public, nexora_private) and their exact
-- privilege-matrix suites are untouched. No synchronized table, trigger, policy or sync RPC is touched.
-- Local and CI tested; NOT applied to hosted. A login password for nexora_api is a deployment detail and is never part of
-- a migration.

create schema nexora_rest;
revoke all on schema nexora_rest from public, anon, authenticated, service_role;

do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'nexora_api') then
    create role nexora_api nologin noinherit nosuperuser nocreatedb nocreaterole nobypassrls;
  end if;
end $$;
grant authenticated to nexora_api with inherit false, set true;
grant usage on schema nexora_rest to nexora_api;

create table nexora_rest.tokens (
  id uuid primary key default gen_random_uuid(),
  client_id uuid not null default gen_random_uuid(),
  owner_id uuid not null references auth.users (id) on delete cascade,
  name text not null check (length(btrim(name)) between 1 and 100),
  token_hash bytea not null unique check (length(token_hash) = 32),
  scopes text[] not null check (
    cardinality(scopes) > 0
    and scopes <@ array['projects:read', 'projects:write', 'projects:delete', 'tasks:read', 'tasks:write', 'tasks:delete']::text[]),
  project_ids uuid[] null check (project_ids is null or cardinality(project_ids) > 0),
  expires_at timestamptz not null,
  revoked_at timestamptz null,
  created_at timestamptz not null default now());
create index tokens_owner_idx on nexora_rest.tokens (owner_id);
create index tokens_client_idx on nexora_rest.tokens (client_id);
alter table nexora_rest.tokens enable row level security;   -- no policy: only the definer functions touch it
revoke all on nexora_rest.tokens from public, anon, authenticated, service_role;

create function nexora_rest.register_token(p_owner uuid, p_client_id uuid, p_name text, p_scopes text[],
  p_project_ids uuid[], p_expires_at timestamptz, p_token_hash bytea) returns uuid
language sql set search_path = '' as $$
  insert into nexora_rest.tokens (owner_id, client_id, name, scopes, project_ids, expires_at, token_hash)
  values (p_owner, coalesce(p_client_id, gen_random_uuid()), p_name, p_scopes, p_project_ids, p_expires_at, p_token_hash)
  returning id
$$;

create function nexora_rest.revoke_token(p_token_id uuid) returns void
language sql set search_path = '' as $$
  update nexora_rest.tokens set revoked_at = coalesce(revoked_at, now()) where id = p_token_id
$$;

create function nexora_rest.token_lookup(p_token_hash bytea)
returns table (token_id uuid, client_id uuid, owner_id uuid, scopes text[], project_ids uuid[])
language sql stable security definer set search_path = '' as $$
  select t.id, t.client_id, t.owner_id, t.scopes, t.project_ids
  from nexora_rest.tokens t
  join auth.users u on u.id = t.owner_id and not u.is_anonymous
  where t.token_hash = p_token_hash and t.revoked_at is null and t.expires_at > now()
$$;

revoke execute on function nexora_rest.register_token(uuid, uuid, text, text[], uuid[], timestamptz, bytea),
  nexora_rest.revoke_token(uuid), nexora_rest.token_lookup(bytea)
  from public, anon, authenticated, service_role;
grant execute on function nexora_rest.token_lookup(bytea) to nexora_api;

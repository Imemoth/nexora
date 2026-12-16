-- Organisation (multi-user) pilot: a SEPARATE company data domain in schema nexora_org.
-- DEV/TEST only. Local disposable databases and CI only; NOT applied to the hosted project (needs the owner's separate,
-- explicit authorization of this exact file). Design: docs/architecture/org-pilot.md.
--
-- What this file does NOT touch: public.projects, public.tasks, public.project_members, every nexora_private and
-- public.nexora_sync_* function, the REST API schema nexora_rest and its role nexora_api. The personal synchronisation
-- reads only public.* rows by owner_id, so company rows can never reach a personal pull or a personal SQLite file.
--
-- Rules (owner decisions 2026-12-16):
--   * The access boundary is the project; tasks and subtasks inherit it. Only direct user grants (no groups yet).
--   * nexora_org.project_role() is the ONLY place a right is decided; it reads the database on every call (never a JWT
--     claim) and gives the org admin NO exception: an admin sees content only through an explicit, audited grant.
--   * Assigning needs an editor caller and an ACTIVE member who is an EDITOR of that project; an assignment never grants.
--   * Revocation leaves assignments in place (no silent data change); they drop out of "assigned to me" at once.
--   * Every write carries base_version (stale -> NXG04, nothing written, no merge) and a client UUIDv7 request_id:
--     a replay returns the stored result only while the caller still has access; an id older than 24 h is refused by its
--     own timestamp, so a late retry after the result store was purged (25 h) can never run as a new write.
--   * No table privileges for anon/authenticated/service_role/nexora_api; reads and writes go through
--     public.nexora_org_* INVOKER wrappers over nexora_org SECURITY DEFINER functions (the D-R pattern).
--
-- Error codes (SQLSTATE): NXG01 not_found (also: no access, other organisation), NXG02 insufficient_role,
-- NXG03 assignee_not_eligible, NXG04 stale_version (DETAIL = current row as JSON), NXG05 request_id_reuse,
-- NXG06 request_expired, NXG07 invalid_request (DETAIL names the field), NXG08 last_admin, NXG09 audit_immutable,
-- NXG10 project_archived.

create schema nexora_org;
revoke all on schema nexora_org from public;

-- ---------------------------------------------------------------------------------------------------------------- tables
create table nexora_org.organizations (
  id uuid primary key default gen_random_uuid(),
  name text not null check (length(btrim(name)) between 1 and 200),
  created_at timestamptz not null default now(),
  created_by uuid references auth.users (id) on delete restrict
);

create table nexora_org.org_members (
  org_id uuid not null references nexora_org.organizations (id) on delete restrict,
  user_id uuid not null references auth.users (id) on delete restrict,
  role text not null check (role in ('admin', 'member')),
  status text not null default 'active' check (status in ('active', 'suspended')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (org_id, user_id)
);
create index org_members_user_idx on nexora_org.org_members (user_id);

create table nexora_org.projects (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references nexora_org.organizations (id) on delete restrict,
  name text not null check (length(btrim(name)) between 1 and 200),
  is_archived boolean not null default false,
  version bigint not null default 1 check (version > 0),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid not null references auth.users (id) on delete restrict,
  unique (id, org_id)
);
create index projects_org_idx on nexora_org.projects (org_id);

create table nexora_org.project_grants (
  project_id uuid not null,
  org_id uuid not null,
  user_id uuid not null,
  role text not null check (role in ('viewer', 'editor')),
  granted_by uuid not null references auth.users (id) on delete restrict,
  granted_at timestamptz not null default now(),
  primary key (project_id, user_id),
  foreign key (project_id, org_id) references nexora_org.projects (id, org_id) on delete restrict,
  foreign key (org_id, user_id) references nexora_org.org_members (org_id, user_id) on delete restrict
);
create index project_grants_user_idx on nexora_org.project_grants (user_id);

create table nexora_org.tasks (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null,
  project_id uuid not null,
  parent_id uuid,
  title text not null check (length(btrim(title)) between 1 and 200),
  notes text not null default '' check (length(notes) <= 16000),
  status text not null default 'open' check (status in ('open', 'in_progress', 'review', 'done', 'archived')),
  priority text not null default 'none' check (priority in ('none', 'low', 'medium', 'high')),
  due_date date,
  sort_order integer not null default 0 check (sort_order >= 0),
  assignee_id uuid,
  version bigint not null default 1 check (version > 0),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid not null references auth.users (id) on delete restrict,
  updated_by uuid not null references auth.users (id) on delete restrict,
  check (parent_id is null or parent_id <> id),
  unique (id, project_id),
  foreign key (project_id, org_id) references nexora_org.projects (id, org_id) on delete restrict,
  foreign key (parent_id, project_id) references nexora_org.tasks (id, project_id) on delete restrict,
  foreign key (org_id, assignee_id) references nexora_org.org_members (org_id, user_id) on delete restrict
);
create index tasks_project_idx on nexora_org.tasks (project_id, parent_id, sort_order);
create index tasks_assignee_idx on nexora_org.tasks (assignee_id) where assignee_id is not null;

create table nexora_org.audit (
  id bigint generated always as identity primary key,
  org_id uuid not null references nexora_org.organizations (id) on delete restrict,
  at timestamptz not null default now(),
  actor_id uuid references auth.users (id) on delete restrict,  -- null: the operator (setup), never a client
  action text not null check (action in ('org.create', 'member.add', 'member.update', 'project.create', 'project.update',
                                         'grant', 'grant.self', 'grant.update', 'grant.update.self', 'revoke', 'revoke.self')),
  project_id uuid,
  subject_user_id uuid,
  before jsonb,
  after jsonb,
  request_id uuid
);
create index audit_org_idx on nexora_org.audit (org_id, id desc);

create table nexora_org.write_results (
  user_id uuid not null,
  request_id uuid not null,
  fn text not null,
  request_hash bytea not null,
  result jsonb not null,
  org_id uuid not null,
  project_id uuid,
  created_at timestamptz not null default now(),
  primary key (user_id, request_id)
);
create index write_results_created_idx on nexora_org.write_results (created_at);

-- RLS on, no policies: any direct access by a non-owner role is denied (defence in depth; there are no grants either).
alter table nexora_org.organizations enable row level security;
alter table nexora_org.org_members enable row level security;
alter table nexora_org.projects enable row level security;
alter table nexora_org.project_grants enable row level security;
alter table nexora_org.tasks enable row level security;
alter table nexora_org.audit enable row level security;
alter table nexora_org.write_results enable row level security;
revoke all on all tables in schema nexora_org from public, anon, authenticated, service_role;
revoke all on all sequences in schema nexora_org from public, anon, authenticated, service_role;

-- ------------------------------------------------------------------------------------------------------------ helpers
create function nexora_org.err(p_code text, p_msg text, p_detail text default null) returns void
language plpgsql set search_path = '' as $$
begin
  if p_detail is null then raise exception using errcode = p_code, message = p_msg;
  else raise exception using errcode = p_code, message = p_msg, detail = p_detail; end if;
end $$;

create function nexora_org.audit_immutable() returns trigger language plpgsql set search_path = '' as $$
begin raise exception using errcode = 'NXG09', message = 'audit_immutable'; end $$;
create trigger audit_no_update before update or delete on nexora_org.audit
  for each row execute function nexora_org.audit_immutable();
create trigger audit_no_truncate before truncate on nexora_org.audit
  for each statement execute function nexora_org.audit_immutable();

create function nexora_org.tasks_no_cycle() returns trigger language plpgsql set search_path = '' as $$
declare cur uuid := new.parent_id; n int := 0;
begin
  while cur is not null loop
    if cur = new.id then raise exception using errcode = 'NXG07', message = 'invalid_request', detail = 'parent_id'; end if;
    select t.parent_id into cur from nexora_org.tasks t where t.id = cur;
    n := n + 1;
    if n > 100000 then raise exception using errcode = 'NXG07', message = 'invalid_request', detail = 'parent_id'; end if;
  end loop;
  return new;
end $$;
create trigger tasks_no_cycle before insert or update of parent_id on nexora_org.tasks
  for each row execute function nexora_org.tasks_no_cycle();

-- Lock order everywhere: organisation (shared, or exclusive for membership changes), then project (exclusive).
create function nexora_org.lock_org_shared(p_org uuid) returns void language sql set search_path = '' as
$$ select pg_advisory_xact_lock_shared(hashtextextended('nexora_org:org:' || p_org::text, 0)) $$;
create function nexora_org.lock_org(p_org uuid) returns void language sql set search_path = '' as
$$ select pg_advisory_xact_lock(hashtextextended('nexora_org:org:' || p_org::text, 0)) $$;
create function nexora_org.lock_project(p_project uuid) returns void language sql set search_path = '' as
$$ select pg_advisory_xact_lock(hashtextextended('nexora_org:project:' || p_project::text, 0)) $$;

-- THE authorization rule: the caller's role on a project, or null. Active membership + a direct grant. No admin bypass.
create function nexora_org.project_role(p_user uuid, p_project uuid) returns text
language sql stable set search_path = '' as $$
  select g.role
    from nexora_org.project_grants g
    join nexora_org.org_members m on m.org_id = g.org_id and m.user_id = g.user_id
   where g.project_id = p_project and g.user_id = p_user and m.status = 'active'
$$;

create function nexora_org.is_admin(p_user uuid, p_org uuid) returns boolean
language sql stable set search_path = '' as $$
  select exists (select 1 from nexora_org.org_members m
                  where m.org_id = p_org and m.user_id = p_user and m.role = 'admin' and m.status = 'active')
$$;

create function nexora_org.is_member(p_user uuid, p_org uuid) returns boolean
language sql stable set search_path = '' as $$
  select exists (select 1 from nexora_org.org_members m
                  where m.org_id = p_org and m.user_id = p_user and m.status = 'active')
$$;

-- request_id must be a UUIDv7 whose timestamp lies in [now - 24 h, now + 5 min].
create function nexora_org.check_request_id(p uuid) returns void
language plpgsql stable set search_path = '' as $$
declare h text; ms bigint; now_ms bigint;
begin
  if p is null then perform nexora_org.err('NXG07', 'invalid_request', 'request_id'); end if;
  h := replace(p::text, '-', '');
  if substr(h, 13, 1) <> '7' then perform nexora_org.err('NXG07', 'invalid_request', 'request_id'); end if;
  ms := ('x' || substr(h, 1, 12))::bit(48)::bigint;
  now_ms := (extract(epoch from now()) * 1000)::bigint;
  if ms < now_ms - 86400000 then perform nexora_org.err('NXG06', 'request_expired'); end if;
  if ms > now_ms + 300000 then perform nexora_org.err('NXG07', 'invalid_request', 'request_id'); end if;
end $$;

create function nexora_org.req_hash(p jsonb) returns bytea language sql immutable set search_path = '' as
$$ select sha256(convert_to(p::text, 'UTF8')) $$;

-- A stored result for this caller and request id, or null. Same id with another call or other content: NXG05.
-- The CALLER must have checked current access before calling this: a revoked caller never gets a stored answer.
create function nexora_org.replay(p_user uuid, p_request uuid, p_fn text, p_hash bytea) returns jsonb
language plpgsql stable set search_path = '' as $$
declare r nexora_org.write_results;
begin
  select * into r from nexora_org.write_results w where w.user_id = p_user and w.request_id = p_request;
  if not found then return null; end if;
  if r.fn <> p_fn or r.request_hash <> p_hash then perform nexora_org.err('NXG05', 'request_id_reuse'); end if;
  return r.result || jsonb_build_object('replayed', true);
end $$;

create function nexora_org.store(p_user uuid, p_request uuid, p_fn text, p_hash bytea, p_org uuid, p_project uuid,
                                 p_result jsonb) returns jsonb
language plpgsql set search_path = '' as $$
begin
  insert into nexora_org.write_results (user_id, request_id, fn, request_hash, result, org_id, project_id)
  values (p_user, p_request, p_fn, p_hash, p_result, p_org, p_project);
  return p_result || jsonb_build_object('replayed', false);
end $$;

create function nexora_org.audit_add(p_org uuid, p_actor uuid, p_action text, p_project uuid, p_subject uuid,
                                     p_before jsonb, p_after jsonb, p_request uuid) returns void
language sql set search_path = '' as $$
  insert into nexora_org.audit (org_id, actor_id, action, project_id, subject_user_id, before, after, request_id)
  values (p_org, p_actor, p_action, p_project, p_subject, p_before, p_after, p_request)
$$;

create function nexora_org.email_of(p_user uuid) returns text language plpgsql stable set search_path = '' as $$
declare e text;
begin
  -- auth.users.email exists on Supabase; the local test fixture adds it where a suite needs it.
  execute 'select email from auth.users where id = $1' into e using p_user;
  return e;
exception when undefined_column then return null;
end $$;

create function nexora_org.task_json(t nexora_org.tasks) returns jsonb language sql stable set search_path = '' as $$
  select jsonb_build_object(
    'id', t.id, 'project_id', t.project_id, 'parent_id', t.parent_id, 'title', t.title, 'notes', t.notes,
    'status', t.status, 'priority', t.priority, 'due_date', t.due_date, 'sort_order', t.sort_order,
    'assignee_id', t.assignee_id,
    'assignee_has_access', case when t.assignee_id is null then null
                                else coalesce(nexora_org.project_role(t.assignee_id, t.project_id) = 'editor', false) end,
    'version', t.version::text, 'created_at', t.created_at, 'updated_at', t.updated_at,
    'created_by', t.created_by, 'updated_by', t.updated_by)
$$;

create function nexora_org.grant_json(g nexora_org.project_grants) returns jsonb language sql stable set search_path = '' as $$
  select jsonb_build_object('user_id', g.user_id, 'email', nexora_org.email_of(g.user_id), 'role', g.role,
                            'granted_by', g.granted_by, 'granted_at', g.granted_at, 'self_granted', g.granted_by = g.user_id)
$$;

-- Field validation shared by create and update: types, known keys. Values are then checked by the table constraints.
create function nexora_org.check_task_input(p jsonb, p_create boolean) returns void
language plpgsql stable set search_path = '' as $$
declare k text;
begin
  if p is null or jsonb_typeof(p) <> 'object' then perform nexora_org.err('NXG07', 'invalid_request', '$'); end if;
  if not p_create and p = '{}'::jsonb then perform nexora_org.err('NXG07', 'invalid_request', '$'); end if;
  for k in select jsonb_object_keys(p) loop
    if not k = any (array['title', 'notes', 'status', 'priority', 'due_date', 'parent_id', 'sort_order']) then
      perform nexora_org.err('NXG07', 'invalid_request', k);
    end if;
    if k in ('title', 'notes', 'status', 'priority') and jsonb_typeof(p -> k) <> 'string' then
      perform nexora_org.err('NXG07', 'invalid_request', k);
    end if;
    if k in ('due_date', 'parent_id') and jsonb_typeof(p -> k) not in ('string', 'null') then
      perform nexora_org.err('NXG07', 'invalid_request', k);
    end if;
    if k = 'sort_order' and (case when jsonb_typeof(p -> k) <> 'number' then true
                                  else (p ->> k)::numeric <> trunc((p ->> k)::numeric) end) then
      perform nexora_org.err('NXG07', 'invalid_request', k);
    end if;
  end loop;
  if p_create and not p ? 'title' then perform nexora_org.err('NXG07', 'invalid_request', 'title'); end if;
end $$;

-- Common prologue of a task-level write: identity, request id, project of the task, locks, current role.
-- Returns the caller's CURRENT role (never null: no access is NXG01, decided under the project lock).
create function nexora_org.enter_project(p_user uuid, p_project uuid) returns text
language plpgsql set search_path = '' as $$
declare v_org uuid; v_role text;
begin
  select p.org_id into v_org from nexora_org.projects p where p.id = p_project;
  if not found then perform nexora_org.err('NXG01', 'not_found'); end if;
  perform nexora_org.lock_org_shared(v_org);
  perform nexora_org.lock_project(p_project);
  v_role := nexora_org.project_role(p_user, p_project);   -- read AFTER the locks: sees every committed revocation
  if v_role is null then perform nexora_org.err('NXG01', 'not_found'); end if;
  return v_role;
end $$;

-- ------------------------------------------------------------------------------------------------ operator (no grants)
-- Creates an organisation and its first admin. Executable only by the database owner (setup), never by a client.
create function nexora_org.create_org(p_name text, p_admin uuid) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_org uuid;
begin
  insert into nexora_org.organizations (name) values (btrim(p_name)) returning id into v_org;
  insert into nexora_org.org_members (org_id, user_id, role) values (v_org, p_admin, 'admin');
  perform nexora_org.audit_add(v_org, null, 'org.create', null, p_admin, null,
                               jsonb_build_object('name', btrim(p_name), 'admin', p_admin), null);
  return v_org;
end $$;

-- Deletes stored write results older than 25 h (ids older than 24 h are already refused by their timestamp).
create function nexora_org.purge_write_results() returns integer
language plpgsql security definer set search_path = '' as $$
declare n int;
begin
  delete from nexora_org.write_results where created_at < now() - interval '25 hours';
  get diagnostics n = row_count;
  return n;
end $$;

-- ------------------------------------------------------------------------------------------------------------- reads
create function nexora_org.my_orgs() returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_uid uuid := nexora_private.sync_user();
begin
  return coalesce((select jsonb_agg(jsonb_build_object('id', o.id, 'name', o.name, 'role', m.role) order by o.name, o.id)
                     from nexora_org.org_members m join nexora_org.organizations o on o.id = m.org_id
                    where m.user_id = v_uid and m.status = 'active'), '[]'::jsonb);
end $$;

create function nexora_org.my_projects(p_org uuid) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_uid uuid := nexora_private.sync_user();
begin
  return coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name, 'is_archived', p.is_archived,
                                                       'role', nexora_org.project_role(v_uid, p.id)) order by p.name, p.id)
                     from nexora_org.projects p
                    where p.org_id = p_org and nexora_org.project_role(v_uid, p.id) is not null), '[]'::jsonb);
end $$;

create function nexora_org.project_tasks(p_project uuid) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_uid uuid := nexora_private.sync_user(); v_role text; v_p nexora_org.projects;
begin
  v_role := nexora_org.project_role(v_uid, p_project);
  if v_role is null then perform nexora_org.err('NXG01', 'not_found'); end if;
  select * into v_p from nexora_org.projects p where p.id = p_project;
  return jsonb_build_object(
    'project', jsonb_build_object('id', v_p.id, 'org_id', v_p.org_id, 'name', v_p.name, 'is_archived', v_p.is_archived,
                                  'version', v_p.version::text, 'role', v_role),
    'tasks', coalesce((select jsonb_agg(nexora_org.task_json(t) order by t.sort_order, t.created_at, t.id)
                         from nexora_org.tasks t where t.project_id = p_project), '[]'::jsonb));
end $$;

create function nexora_org.task_get(p_task uuid) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_uid uuid := nexora_private.sync_user(); v_t nexora_org.tasks; v_role text;
begin
  select * into v_t from nexora_org.tasks t where t.id = p_task;
  if found then v_role := nexora_org.project_role(v_uid, v_t.project_id); end if;
  if v_role is null then perform nexora_org.err('NXG01', 'not_found'); end if;
  return jsonb_build_object('task', nexora_org.task_json(v_t), 'role', v_role);
end $$;

-- "Assigned to me": assignments INTERSECTED with the caller's current access (an assignment never grants).
create function nexora_org.assigned_to_me(p_org uuid) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_uid uuid := nexora_private.sync_user();
begin
  return coalesce((select jsonb_agg(nexora_org.task_json(t) || jsonb_build_object('project_name', p.name,
                                    'role', nexora_org.project_role(v_uid, t.project_id))
                                    order by t.due_date nulls last, t.created_at, t.id)
                     from nexora_org.tasks t join nexora_org.projects p on p.id = t.project_id
                    where t.assignee_id = v_uid and (p_org is null or t.org_id = p_org)
                      and t.status <> 'archived'
                      and nexora_org.project_role(v_uid, t.project_id) is not null), '[]'::jsonb);
end $$;

-- Who has access to this project (visible to every viewer/editor of it): the self-grant mark is public inside the project.
create function nexora_org.project_access(p_project uuid) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_uid uuid := nexora_private.sync_user();
begin
  if nexora_org.project_role(v_uid, p_project) is null then perform nexora_org.err('NXG01', 'not_found'); end if;
  return coalesce((select jsonb_agg(nexora_org.grant_json(g) || jsonb_build_object('active', m.status = 'active')
                                    order by g.granted_at, g.user_id)
                     from nexora_org.project_grants g
                     join nexora_org.org_members m on m.org_id = g.org_id and m.user_id = g.user_id
                    where g.project_id = p_project), '[]'::jsonb);
end $$;

-- Admin metadata: names (neutral by policy), archived flag, grants. NEVER task counts, activity or content.
create function nexora_org.admin_members(p_org uuid) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_uid uuid := nexora_private.sync_user();
begin
  if not nexora_org.is_admin(v_uid, p_org) then perform nexora_org.err('NXG01', 'not_found'); end if;
  return coalesce((select jsonb_agg(jsonb_build_object('user_id', m.user_id, 'email', nexora_org.email_of(m.user_id),
                                    'role', m.role, 'status', m.status) order by m.created_at, m.user_id)
                     from nexora_org.org_members m where m.org_id = p_org), '[]'::jsonb);
end $$;

create function nexora_org.admin_projects(p_org uuid) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_uid uuid := nexora_private.sync_user();
begin
  if not nexora_org.is_admin(v_uid, p_org) then perform nexora_org.err('NXG01', 'not_found'); end if;
  return coalesce((select jsonb_agg(jsonb_build_object(
                      'id', p.id, 'name', p.name, 'is_archived', p.is_archived, 'version', p.version::text,
                      'created_at', p.created_at,
                      'grants', coalesce((select jsonb_agg(nexora_org.grant_json(g) order by g.granted_at, g.user_id)
                                            from nexora_org.project_grants g where g.project_id = p.id), '[]'::jsonb))
                      order by p.name, p.id)
                     from nexora_org.projects p where p.org_id = p_org), '[]'::jsonb);
end $$;

-- "What does X see, and why": every project of the organisation with X's role and its source (direct grant only).
create function nexora_org.admin_access_of(p_org uuid, p_user uuid) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_uid uuid := nexora_private.sync_user();
begin
  if not nexora_org.is_admin(v_uid, p_org) then perform nexora_org.err('NXG01', 'not_found'); end if;
  if not exists (select 1 from nexora_org.org_members m where m.org_id = p_org and m.user_id = p_user) then
    perform nexora_org.err('NXG01', 'not_found');
  end if;
  return jsonb_build_object(
    'member', (select jsonb_build_object('user_id', m.user_id, 'email', nexora_org.email_of(m.user_id), 'role', m.role,
                                         'status', m.status)
                 from nexora_org.org_members m where m.org_id = p_org and m.user_id = p_user),
    'projects', coalesce((select jsonb_agg(jsonb_build_object(
                   'project_id', p.id, 'name', p.name, 'is_archived', p.is_archived,
                   'role', nexora_org.project_role(p_user, p.id),
                   'source', case when g.user_id is null then null when nexora_org.is_member(p_user, p_org) then 'direct'
                                  else 'direct (member suspended)' end,
                   'granted_by', g.granted_by, 'granted_at', g.granted_at, 'self_granted', g.granted_by = g.user_id)
                   order by p.name, p.id)
                 from nexora_org.projects p
                 left join nexora_org.project_grants g on g.project_id = p.id and g.user_id = p_user
                where p.org_id = p_org), '[]'::jsonb));
end $$;

-- Revocation preview: the current role and only a yes/no about open assignments (no count, no title).
create function nexora_org.admin_revoke_preview(p_project uuid, p_user uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_uid uuid := nexora_private.sync_user(); v_org uuid;
begin
  select p.org_id into v_org from nexora_org.projects p where p.id = p_project;
  if v_org is null or not nexora_org.is_admin(v_uid, v_org) then perform nexora_org.err('NXG01', 'not_found'); end if;
  return jsonb_build_object('role', (select g.role from nexora_org.project_grants g where g.project_id = p_project and g.user_id = p_user),
                            'has_open_assignment', exists (select 1 from nexora_org.tasks t where t.project_id = p_project
                                                             and t.assignee_id = p_user and t.status not in ('done', 'archived')));
end $$;

create function nexora_org.admin_audit(p_org uuid, p_limit integer default 100) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_uid uuid := nexora_private.sync_user();
begin
  if not nexora_org.is_admin(v_uid, p_org) then perform nexora_org.err('NXG01', 'not_found'); end if;
  return coalesce((select jsonb_agg(to_jsonb(x) - 'org_id' order by x.id desc)
                     from (select * from nexora_org.audit a where a.org_id = p_org order by a.id desc
                            limit least(greatest(coalesce(p_limit, 100), 1), 500)) x), '[]'::jsonb);
end $$;

-- ------------------------------------------------------------------------------------------------------- task writes
create function nexora_org.task_create(p_project uuid, p_input jsonb, p_request_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_uid uuid := nexora_private.sync_user(); v_role text; v_hash bytea; v_r jsonb; v_p nexora_org.projects;
        v_t nexora_org.tasks;
begin
  perform nexora_org.check_request_id(p_request_id);
  v_hash := nexora_org.req_hash(jsonb_build_object('project', p_project, 'input', p_input));
  v_role := nexora_org.enter_project(v_uid, p_project);
  v_r := nexora_org.replay(v_uid, p_request_id, 'task_create', v_hash);
  if v_r is not null then return v_r; end if;
  if v_role <> 'editor' then perform nexora_org.err('NXG02', 'insufficient_role'); end if;
  select * into v_p from nexora_org.projects p where p.id = p_project;
  if v_p.is_archived then perform nexora_org.err('NXG10', 'project_archived'); end if;
  perform nexora_org.check_task_input(p_input, true);
  begin
    insert into nexora_org.tasks (org_id, project_id, parent_id, title, notes, status, priority, due_date, sort_order,
                                  created_by, updated_by)
    values (v_p.org_id, p_project, (p_input ->> 'parent_id')::uuid, btrim(p_input ->> 'title'),
            coalesce(p_input ->> 'notes', ''), coalesce(p_input ->> 'status', 'open'),
            coalesce(p_input ->> 'priority', 'none'), (p_input ->> 'due_date')::date,
            coalesce((p_input ->> 'sort_order')::int,
                     (select coalesce(max(t.sort_order) + 1, 0) from nexora_org.tasks t where t.project_id = p_project
                        and t.parent_id is not distinct from (p_input ->> 'parent_id')::uuid)),
            v_uid, v_uid)
    returning * into v_t;
  exception
    when foreign_key_violation then perform nexora_org.err('NXG07', 'invalid_request', 'parent_id');
    when check_violation or not_null_violation or invalid_text_representation or invalid_datetime_format
         or datetime_field_overflow or numeric_value_out_of_range then
      perform nexora_org.err('NXG07', 'invalid_request', 'value');
  end;
  return nexora_org.store(v_uid, p_request_id, 'task_create', v_hash, v_p.org_id, p_project,
                          jsonb_build_object('task', nexora_org.task_json(v_t)));
end $$;

create function nexora_org.task_update(p_task uuid, p_base_version bigint, p_patch jsonb, p_request_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_uid uuid := nexora_private.sync_user(); v_role text; v_hash bytea; v_r jsonb; v_cur nexora_org.tasks;
        v_t nexora_org.tasks; v_project uuid; v_archived boolean;
begin
  perform nexora_org.check_request_id(p_request_id);
  v_hash := nexora_org.req_hash(jsonb_build_object('task', p_task, 'base', p_base_version, 'patch', p_patch));
  select t.project_id into v_project from nexora_org.tasks t where t.id = p_task;
  if v_project is null then perform nexora_org.err('NXG01', 'not_found'); end if;
  v_role := nexora_org.enter_project(v_uid, v_project);
  v_r := nexora_org.replay(v_uid, p_request_id, 'task_update', v_hash);
  if v_r is not null then return v_r; end if;
  if v_role <> 'editor' then perform nexora_org.err('NXG02', 'insufficient_role'); end if;
  select p.is_archived into v_archived from nexora_org.projects p where p.id = v_project;
  if v_archived then perform nexora_org.err('NXG10', 'project_archived'); end if;
  perform nexora_org.check_task_input(p_patch, false);
  select * into v_cur from nexora_org.tasks t where t.id = p_task for update;
  if p_base_version is null or p_base_version <> v_cur.version then
    perform nexora_org.err('NXG04', 'stale_version', nexora_org.task_json(v_cur)::text);
  end if;
  begin
    update nexora_org.tasks t set
      title = case when p_patch ? 'title' then btrim(p_patch ->> 'title') else t.title end,
      notes = case when p_patch ? 'notes' then p_patch ->> 'notes' else t.notes end,
      status = case when p_patch ? 'status' then p_patch ->> 'status' else t.status end,
      priority = case when p_patch ? 'priority' then p_patch ->> 'priority' else t.priority end,
      due_date = case when p_patch ? 'due_date' then (p_patch ->> 'due_date')::date else t.due_date end,
      parent_id = case when p_patch ? 'parent_id' then (p_patch ->> 'parent_id')::uuid else t.parent_id end,
      sort_order = case when p_patch ? 'sort_order' then (p_patch ->> 'sort_order')::int else t.sort_order end,
      version = t.version + 1, updated_at = now(), updated_by = v_uid
    where t.id = p_task
    returning * into v_t;
  exception
    when foreign_key_violation then perform nexora_org.err('NXG07', 'invalid_request', 'parent_id');
    when check_violation or not_null_violation or invalid_text_representation or invalid_datetime_format
         or datetime_field_overflow or numeric_value_out_of_range then
      perform nexora_org.err('NXG07', 'invalid_request', 'value');
  end;
  return nexora_org.store(v_uid, p_request_id, 'task_update', v_hash, v_t.org_id, v_project,
                          jsonb_build_object('task', nexora_org.task_json(v_t)));
end $$;

-- Assign (p_assignee) or clear (null). Caller: editor. Assignee: ACTIVE member AND editor of this project, decided under
-- the project lock. Every refusal of the assignee is the same NXG03 (no hint whether the user exists elsewhere).
create function nexora_org.task_assign(p_task uuid, p_base_version bigint, p_assignee uuid, p_request_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_uid uuid := nexora_private.sync_user(); v_role text; v_hash bytea; v_r jsonb; v_cur nexora_org.tasks;
        v_t nexora_org.tasks; v_project uuid; v_archived boolean;
begin
  perform nexora_org.check_request_id(p_request_id);
  v_hash := nexora_org.req_hash(jsonb_build_object('task', p_task, 'base', p_base_version, 'assignee', p_assignee));
  select t.project_id into v_project from nexora_org.tasks t where t.id = p_task;
  if v_project is null then perform nexora_org.err('NXG01', 'not_found'); end if;
  v_role := nexora_org.enter_project(v_uid, v_project);
  v_r := nexora_org.replay(v_uid, p_request_id, 'task_assign', v_hash);
  if v_r is not null then return v_r; end if;
  if v_role <> 'editor' then perform nexora_org.err('NXG02', 'insufficient_role'); end if;
  select p.is_archived into v_archived from nexora_org.projects p where p.id = v_project;
  if v_archived then perform nexora_org.err('NXG10', 'project_archived'); end if;
  if p_assignee is not null and coalesce(nexora_org.project_role(p_assignee, v_project), '') <> 'editor' then
    perform nexora_org.err('NXG03', 'assignee_not_eligible');
  end if;
  select * into v_cur from nexora_org.tasks t where t.id = p_task for update;
  if p_base_version is null or p_base_version <> v_cur.version then
    perform nexora_org.err('NXG04', 'stale_version', nexora_org.task_json(v_cur)::text);
  end if;
  update nexora_org.tasks t set assignee_id = p_assignee, version = t.version + 1, updated_at = now(), updated_by = v_uid
   where t.id = p_task returning * into v_t;
  return nexora_org.store(v_uid, p_request_id, 'task_assign', v_hash, v_t.org_id, v_project,
                          jsonb_build_object('task', nexora_org.task_json(v_t)));
end $$;

-- ------------------------------------------------------------------------------------------------------ admin writes
create function nexora_org.admin_member_add(p_org uuid, p_email text, p_role text, p_request_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_uid uuid := nexora_private.sync_user(); v_hash bytea; v_r jsonb; v_user uuid;
begin
  perform nexora_org.check_request_id(p_request_id);
  v_hash := nexora_org.req_hash(jsonb_build_object('org', p_org, 'email', lower(btrim(p_email)), 'role', p_role));
  if not exists (select 1 from nexora_org.organizations o where o.id = p_org) then perform nexora_org.err('NXG01', 'not_found'); end if;
  perform nexora_org.lock_org(p_org);
  if not nexora_org.is_admin(v_uid, p_org) then perform nexora_org.err('NXG01', 'not_found'); end if;
  v_r := nexora_org.replay(v_uid, p_request_id, 'admin_member_add', v_hash);
  if v_r is not null then return v_r; end if;
  if p_role is null or p_role not in ('admin', 'member') then perform nexora_org.err('NXG07', 'invalid_request', 'role'); end if;
  execute 'select id from auth.users where lower(email) = $1 and not is_anonymous' into v_user using lower(btrim(p_email));
  if v_user is null then perform nexora_org.err('NXG07', 'invalid_request', 'email'); end if;
  if exists (select 1 from nexora_org.org_members m where m.org_id = p_org and m.user_id = v_user) then
    perform nexora_org.err('NXG07', 'invalid_request', 'already_member');
  end if;
  insert into nexora_org.org_members (org_id, user_id, role) values (p_org, v_user, p_role);
  perform nexora_org.audit_add(p_org, v_uid, 'member.add', null, v_user, null,
                               jsonb_build_object('role', p_role, 'status', 'active'), p_request_id);
  return nexora_org.store(v_uid, p_request_id, 'admin_member_add', v_hash, p_org, null,
                          jsonb_build_object('member', jsonb_build_object('user_id', v_user, 'role', p_role, 'status', 'active')));
end $$;

create function nexora_org.admin_member_update(p_org uuid, p_user uuid, p_role text, p_status text, p_request_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_uid uuid := nexora_private.sync_user(); v_hash bytea; v_r jsonb; v_m nexora_org.org_members; v_new nexora_org.org_members;
begin
  perform nexora_org.check_request_id(p_request_id);
  v_hash := nexora_org.req_hash(jsonb_build_object('org', p_org, 'user', p_user, 'role', p_role, 'status', p_status));
  if not exists (select 1 from nexora_org.organizations o where o.id = p_org) then perform nexora_org.err('NXG01', 'not_found'); end if;
  perform nexora_org.lock_org(p_org);   -- exclusive: waits for every in-flight write of this organisation
  if not nexora_org.is_admin(v_uid, p_org) then perform nexora_org.err('NXG01', 'not_found'); end if;
  v_r := nexora_org.replay(v_uid, p_request_id, 'admin_member_update', v_hash);
  if v_r is not null then return v_r; end if;
  if (p_role is not null and p_role not in ('admin', 'member')) or (p_status is not null and p_status not in ('active', 'suspended'))
     or (p_role is null and p_status is null) then
    perform nexora_org.err('NXG07', 'invalid_request', 'role/status');
  end if;
  select * into v_m from nexora_org.org_members m where m.org_id = p_org and m.user_id = p_user for update;
  if not found then perform nexora_org.err('NXG01', 'not_found'); end if;
  update nexora_org.org_members m set role = coalesce(p_role, m.role), status = coalesce(p_status, m.status), updated_at = now()
   where m.org_id = p_org and m.user_id = p_user returning * into v_new;
  if not exists (select 1 from nexora_org.org_members m where m.org_id = p_org and m.role = 'admin' and m.status = 'active') then
    perform nexora_org.err('NXG08', 'last_admin');
  end if;
  perform nexora_org.audit_add(p_org, v_uid, 'member.update', null, p_user,
                               jsonb_build_object('role', v_m.role, 'status', v_m.status),
                               jsonb_build_object('role', v_new.role, 'status', v_new.status), p_request_id);
  return nexora_org.store(v_uid, p_request_id, 'admin_member_update', v_hash, p_org, null,
                          jsonb_build_object('member', jsonb_build_object('user_id', p_user, 'role', v_new.role, 'status', v_new.status)));
end $$;

-- The creator gets NO right on the new project (no automatic content access for the admin).
create function nexora_org.admin_project_create(p_org uuid, p_name text, p_request_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_uid uuid := nexora_private.sync_user(); v_hash bytea; v_r jsonb; v_p nexora_org.projects;
begin
  perform nexora_org.check_request_id(p_request_id);
  v_hash := nexora_org.req_hash(jsonb_build_object('org', p_org, 'name', p_name));
  if not exists (select 1 from nexora_org.organizations o where o.id = p_org) then perform nexora_org.err('NXG01', 'not_found'); end if;
  perform nexora_org.lock_org_shared(p_org);
  if not nexora_org.is_admin(v_uid, p_org) then perform nexora_org.err('NXG01', 'not_found'); end if;
  v_r := nexora_org.replay(v_uid, p_request_id, 'admin_project_create', v_hash);
  if v_r is not null then return v_r; end if;
  begin
    insert into nexora_org.projects (org_id, name, created_by) values (p_org, btrim(p_name), v_uid) returning * into v_p;
  exception when check_violation or not_null_violation then perform nexora_org.err('NXG07', 'invalid_request', 'name');
  end;
  perform nexora_org.audit_add(p_org, v_uid, 'project.create', v_p.id, null, null,
                               jsonb_build_object('name', v_p.name), p_request_id);
  return nexora_org.store(v_uid, p_request_id, 'admin_project_create', v_hash, p_org, v_p.id,
                          jsonb_build_object('project', jsonb_build_object('id', v_p.id, 'name', v_p.name,
                                             'is_archived', v_p.is_archived, 'version', v_p.version::text)));
end $$;

create function nexora_org.admin_project_update(p_project uuid, p_base_version bigint, p_patch jsonb, p_request_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_uid uuid := nexora_private.sync_user(); v_hash bytea; v_r jsonb; v_org uuid; v_cur nexora_org.projects;
        v_p nexora_org.projects; k text;
begin
  perform nexora_org.check_request_id(p_request_id);
  v_hash := nexora_org.req_hash(jsonb_build_object('project', p_project, 'base', p_base_version, 'patch', p_patch));
  select p.org_id into v_org from nexora_org.projects p where p.id = p_project;
  if v_org is null then perform nexora_org.err('NXG01', 'not_found'); end if;
  perform nexora_org.lock_org_shared(v_org);
  perform nexora_org.lock_project(p_project);
  if not nexora_org.is_admin(v_uid, v_org) then perform nexora_org.err('NXG01', 'not_found'); end if;
  v_r := nexora_org.replay(v_uid, p_request_id, 'admin_project_update', v_hash);
  if v_r is not null then return v_r; end if;
  if p_patch is null or jsonb_typeof(p_patch) <> 'object' or p_patch = '{}'::jsonb then
    perform nexora_org.err('NXG07', 'invalid_request', '$');
  end if;
  for k in select jsonb_object_keys(p_patch) loop
    if k = 'name' and jsonb_typeof(p_patch -> k) = 'string' then continue; end if;
    if k = 'is_archived' and jsonb_typeof(p_patch -> k) = 'boolean' then continue; end if;
    perform nexora_org.err('NXG07', 'invalid_request', k);
  end loop;
  select * into v_cur from nexora_org.projects p where p.id = p_project for update;
  if p_base_version is null or p_base_version <> v_cur.version then
    perform nexora_org.err('NXG04', 'stale_version', jsonb_build_object('id', v_cur.id, 'name', v_cur.name,
                           'is_archived', v_cur.is_archived, 'version', v_cur.version::text)::text);
  end if;
  begin
    update nexora_org.projects p set
      name = case when p_patch ? 'name' then btrim(p_patch ->> 'name') else p.name end,
      is_archived = case when p_patch ? 'is_archived' then (p_patch ->> 'is_archived')::boolean else p.is_archived end,
      version = p.version + 1, updated_at = now()
    where p.id = p_project returning * into v_p;
  exception when check_violation then perform nexora_org.err('NXG07', 'invalid_request', 'name');
  end;
  perform nexora_org.audit_add(v_org, v_uid, 'project.update', p_project, null,
                               jsonb_build_object('name', v_cur.name, 'is_archived', v_cur.is_archived),
                               jsonb_build_object('name', v_p.name, 'is_archived', v_p.is_archived), p_request_id);
  return nexora_org.store(v_uid, p_request_id, 'admin_project_update', v_hash, v_org, p_project,
                          jsonb_build_object('project', jsonb_build_object('id', v_p.id, 'name', v_p.name,
                                             'is_archived', v_p.is_archived, 'version', v_p.version::text)));
end $$;

-- Grant or change a direct project right. A grant to oneself is allowed without a second approver and is audited as
-- grant.self / grant.update.self. The grantee must be an ACTIVE member of the same organisation.
create function nexora_org.admin_grant(p_project uuid, p_user uuid, p_role text, p_request_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_uid uuid := nexora_private.sync_user(); v_hash bytea; v_r jsonb; v_org uuid; v_old text; v_g nexora_org.project_grants;
        v_action text;
begin
  perform nexora_org.check_request_id(p_request_id);
  v_hash := nexora_org.req_hash(jsonb_build_object('project', p_project, 'user', p_user, 'role', p_role));
  select p.org_id into v_org from nexora_org.projects p where p.id = p_project;
  if v_org is null then perform nexora_org.err('NXG01', 'not_found'); end if;
  perform nexora_org.lock_org_shared(v_org);
  perform nexora_org.lock_project(p_project);
  if not nexora_org.is_admin(v_uid, v_org) then perform nexora_org.err('NXG01', 'not_found'); end if;
  v_r := nexora_org.replay(v_uid, p_request_id, 'admin_grant', v_hash);
  if v_r is not null then return v_r; end if;
  if p_role is null or p_role not in ('viewer', 'editor') then perform nexora_org.err('NXG07', 'invalid_request', 'role'); end if;
  if not nexora_org.is_member(p_user, v_org) then perform nexora_org.err('NXG07', 'invalid_request', 'user'); end if;
  select g.role into v_old from nexora_org.project_grants g where g.project_id = p_project and g.user_id = p_user for update;
  if v_old is null then
    insert into nexora_org.project_grants (project_id, org_id, user_id, role, granted_by)
    values (p_project, v_org, p_user, p_role, v_uid) returning * into v_g;
    v_action := case when p_user = v_uid then 'grant.self' else 'grant' end;
  elsif v_old <> p_role then
    update nexora_org.project_grants g set role = p_role, granted_by = v_uid, granted_at = now()
     where g.project_id = p_project and g.user_id = p_user returning * into v_g;
    v_action := case when p_user = v_uid then 'grant.update.self' else 'grant.update' end;
  else
    select * into v_g from nexora_org.project_grants g where g.project_id = p_project and g.user_id = p_user;
  end if;
  if v_action is not null then
    perform nexora_org.audit_add(v_org, v_uid, v_action, p_project, p_user,
                                 case when v_old is null then null else jsonb_build_object('role', v_old) end,
                                 jsonb_build_object('role', p_role), p_request_id);
  end if;
  return nexora_org.store(v_uid, p_request_id, 'admin_grant', v_hash, v_org, p_project,
                          jsonb_build_object('grant', nexora_org.grant_json(v_g), 'changed', v_action is not null));
end $$;

-- Revoke. Assignments stay (no silent data change); the audit records only whether one was open (yes/no).
create function nexora_org.admin_revoke(p_project uuid, p_user uuid, p_request_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_uid uuid := nexora_private.sync_user(); v_hash bytea; v_r jsonb; v_org uuid; v_old text; v_open boolean;
begin
  perform nexora_org.check_request_id(p_request_id);
  v_hash := nexora_org.req_hash(jsonb_build_object('project', p_project, 'user', p_user));
  select p.org_id into v_org from nexora_org.projects p where p.id = p_project;
  if v_org is null then perform nexora_org.err('NXG01', 'not_found'); end if;
  perform nexora_org.lock_org_shared(v_org);
  perform nexora_org.lock_project(p_project);   -- serialises with every write of this project
  if not nexora_org.is_admin(v_uid, v_org) then perform nexora_org.err('NXG01', 'not_found'); end if;
  v_r := nexora_org.replay(v_uid, p_request_id, 'admin_revoke', v_hash);
  if v_r is not null then return v_r; end if;
  delete from nexora_org.project_grants g where g.project_id = p_project and g.user_id = p_user returning g.role into v_old;
  if v_old is not null then
    v_open := exists (select 1 from nexora_org.tasks t where t.project_id = p_project and t.assignee_id = p_user
                        and t.status not in ('done', 'archived'));
    perform nexora_org.audit_add(v_org, v_uid, case when p_user = v_uid then 'revoke.self' else 'revoke' end, p_project, p_user,
                                 jsonb_build_object('role', v_old), jsonb_build_object('has_open_assignment', v_open), p_request_id);
  end if;
  return nexora_org.store(v_uid, p_request_id, 'admin_revoke', v_hash, v_org, p_project,
                          jsonb_build_object('revoked', v_old is not null));
end $$;

-- -------------------------------------------------------------------------------------- privileges and PostgREST wrappers
revoke all on all functions in schema nexora_org from public, anon, authenticated, service_role;

do $$
declare f record;
begin
  -- the entry points a signed-in user may reach (through the public wrappers only; nexora_org is not an exposed schema)
  for f in select p.oid::regprocedure as sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'nexora_org' and p.proname in (
              'my_orgs', 'my_projects', 'project_tasks', 'task_get', 'assigned_to_me', 'project_access',
              'admin_members', 'admin_projects', 'admin_access_of', 'admin_revoke_preview', 'admin_audit',
              'task_create', 'task_update', 'task_assign',
              'admin_member_add', 'admin_member_update', 'admin_project_create', 'admin_project_update',
              'admin_grant', 'admin_revoke')
  loop
    execute format('grant execute on function %s to authenticated', f.sig);
  end loop;
end $$;
grant usage on schema nexora_org to authenticated;

create function public.nexora_org_my_orgs() returns jsonb language sql security invoker set search_path = '' as
$$ select nexora_org.my_orgs() $$;
create function public.nexora_org_my_projects(p_org uuid) returns jsonb language sql security invoker set search_path = '' as
$$ select nexora_org.my_projects(p_org) $$;
create function public.nexora_org_project_tasks(p_project uuid) returns jsonb language sql security invoker set search_path = '' as
$$ select nexora_org.project_tasks(p_project) $$;
create function public.nexora_org_task(p_task uuid) returns jsonb language sql security invoker set search_path = '' as
$$ select nexora_org.task_get(p_task) $$;
create function public.nexora_org_assigned_to_me(p_org uuid default null) returns jsonb language sql security invoker set search_path = '' as
$$ select nexora_org.assigned_to_me(p_org) $$;
create function public.nexora_org_project_access(p_project uuid) returns jsonb language sql security invoker set search_path = '' as
$$ select nexora_org.project_access(p_project) $$;
create function public.nexora_org_admin_members(p_org uuid) returns jsonb language sql security invoker set search_path = '' as
$$ select nexora_org.admin_members(p_org) $$;
create function public.nexora_org_admin_projects(p_org uuid) returns jsonb language sql security invoker set search_path = '' as
$$ select nexora_org.admin_projects(p_org) $$;
create function public.nexora_org_admin_access_of(p_org uuid, p_user uuid) returns jsonb language sql security invoker set search_path = '' as
$$ select nexora_org.admin_access_of(p_org, p_user) $$;
create function public.nexora_org_admin_revoke_preview(p_project uuid, p_user uuid) returns jsonb language sql security invoker set search_path = '' as
$$ select nexora_org.admin_revoke_preview(p_project, p_user) $$;
create function public.nexora_org_admin_audit(p_org uuid, p_limit integer default 100) returns jsonb language sql security invoker set search_path = '' as
$$ select nexora_org.admin_audit(p_org, p_limit) $$;
create function public.nexora_org_task_create(p_project uuid, p_input jsonb, p_request_id uuid) returns jsonb language sql security invoker set search_path = '' as
$$ select nexora_org.task_create(p_project, p_input, p_request_id) $$;
create function public.nexora_org_task_update(p_task uuid, p_base_version bigint, p_patch jsonb, p_request_id uuid) returns jsonb language sql security invoker set search_path = '' as
$$ select nexora_org.task_update(p_task, p_base_version, p_patch, p_request_id) $$;
create function public.nexora_org_task_assign(p_task uuid, p_base_version bigint, p_assignee uuid, p_request_id uuid) returns jsonb language sql security invoker set search_path = '' as
$$ select nexora_org.task_assign(p_task, p_base_version, p_assignee, p_request_id) $$;
create function public.nexora_org_admin_member_add(p_org uuid, p_email text, p_role text, p_request_id uuid) returns jsonb language sql security invoker set search_path = '' as
$$ select nexora_org.admin_member_add(p_org, p_email, p_role, p_request_id) $$;
create function public.nexora_org_admin_member_update(p_org uuid, p_user uuid, p_role text, p_status text, p_request_id uuid) returns jsonb language sql security invoker set search_path = '' as
$$ select nexora_org.admin_member_update(p_org, p_user, p_role, p_status, p_request_id) $$;
create function public.nexora_org_admin_project_create(p_org uuid, p_name text, p_request_id uuid) returns jsonb language sql security invoker set search_path = '' as
$$ select nexora_org.admin_project_create(p_org, p_name, p_request_id) $$;
create function public.nexora_org_admin_project_update(p_project uuid, p_base_version bigint, p_patch jsonb, p_request_id uuid) returns jsonb language sql security invoker set search_path = '' as
$$ select nexora_org.admin_project_update(p_project, p_base_version, p_patch, p_request_id) $$;
create function public.nexora_org_admin_grant(p_project uuid, p_user uuid, p_role text, p_request_id uuid) returns jsonb language sql security invoker set search_path = '' as
$$ select nexora_org.admin_grant(p_project, p_user, p_role, p_request_id) $$;
create function public.nexora_org_admin_revoke(p_project uuid, p_user uuid, p_request_id uuid) returns jsonb language sql security invoker set search_path = '' as
$$ select nexora_org.admin_revoke(p_project, p_user, p_request_id) $$;

do $$
declare f record;
begin
  for f in select p.oid::regprocedure as sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'public' and p.proname like 'nexora\_org\_%'
  loop
    execute format('revoke all on function %s from public, anon, service_role', f.sig);
    execute format('grant execute on function %s to authenticated', f.sig);
  end loop;
end $$;

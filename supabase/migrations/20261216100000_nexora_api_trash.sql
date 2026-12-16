-- REST API v1 x recoverable Trash (ADR 0005). Applies AFTER 20261215100000_nexora_trash.sql (it names the Trash columns);
-- the API migrations 20261213100000/20261213110000 sort before the Trash migration and therefore cannot know them.
-- LOCAL/CI ONLY, NOT APPLIED to hosted: it needs the owner's separate approval of this exact file.
--
-- Contract (decided here, see docs/api/rest-v1/Nexora-REST-API-v1-terv.md, section "Trash"):
--   * A TRASHED row (trashed_at is not null) is invisible to REST exactly like a tombstone: reads, lists, writes and deletes
--     answer 404 / omit it (the read side is api/src/queries.ts). REST never sets or clears trashed_at, so REST can neither
--     trash nor revive anything; the Trash is a desktop feature, restore is the desktop's.
--   * REST DELETE is unchanged: a permanent tombstone for a LIVE row; it is NOT turned into a recoverable delete.
--   * Nothing is created in a trashed project or under a trashed task (404 for the project, 422 invalid_reference for the
--     parent), and a live task cannot be moved under a trashed one.
--   * Emptiness checks are unchanged on purpose: a trashed task or subtask still counts as content, so a project or task that
--     only has trashed content is 409 resource_not_empty (deleting the parent would strand a restorable child).
--   * "last_project" counts only projects that are neither deleted nor trashed.
-- Only function bodies change (CREATE OR REPLACE keeps the owner and the grants). Rollback: supabase/rollback/20261216100000_rollback_api_trash.sql.

create or replace function nexora_rest.assert_parent(p_owner uuid, p_project uuid, p_parent uuid, p_self uuid) returns void
language plpgsql set search_path = '' as $$
begin
  perform 1 from public.tasks t
   where t.id = p_parent and t.owner_id = p_owner and t.project_id = p_project and t.deleted_at is null and t.trashed_at is null and t.status <> 'archived';
  if not found or p_parent = p_self then
    raise exception 'parent_id' using errcode = 'NXR02', detail = 'invalid_reference';
  end if;
  if p_self is not null and exists (
    with recursive up(id, parent_id) as (
      select t.id, t.parent_id from public.tasks t where t.id = p_parent
      union
      select t.id, t.parent_id from public.tasks t join up on t.id = up.parent_id)
    select 1 from up where up.id = p_self) then
    raise exception 'parent_id' using errcode = 'NXR02', detail = 'invalid_reference';
  end if;
end $$;

create or replace function nexora_rest.project_create(p_allow uuid[], p_client text, p_key text, p_hash bytea, p_name text, p_sort_order int) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_owner uuid; v_idem jsonb; v_row public.projects; v_sort numeric;
begin
  v_owner := nexora_rest.actor();
  if p_allow is not null then raise exception 'forbidden_scope' using errcode = 'NXR01'; end if;   -- creating projects needs an account-level token
  v_idem := nexora_rest.idem_begin(v_owner, p_client, 'projects', p_key, p_hash);
  if v_idem is not null then
    perform 1 from public.projects p where p.id = (v_idem ->> 'resource_id')::uuid and p.owner_id = v_owner and p.deleted_at is null and p.trashed_at is null;
    if not found then raise exception 'not_found' using errcode = 'NXR01'; end if;
    return jsonb_build_object('replayed', true, 'row', v_idem -> 'response');
  end if;
  v_sort := coalesce(p_sort_order::numeric,
    (select coalesce(max(p.sort_order) + 1, 0) from public.projects p where p.owner_id = v_owner and p.deleted_at is null));
  if v_sort > 2147483647 then raise exception 'sort_order' using errcode = 'NXR02', detail = 'out_of_range'; end if;
  insert into public.projects (owner_id, name, sort_order) values (v_owner, p_name, v_sort) returning * into v_row;
  insert into nexora_rest.idempotency (owner_id, client_key, route, key, request_hash, resource_id, response)
    values (v_owner, p_client, 'projects', p_key, p_hash, v_row.id, nexora_rest.project_json(v_row));
  return jsonb_build_object('replayed', false, 'row', nexora_rest.project_json(v_row));
end $$;

create or replace function nexora_rest.project_update(p_allow uuid[], p_id uuid, p_if_match text, p_patch jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_owner uuid; v_cur public.projects; v_new public.projects;
begin
  v_owner := nexora_rest.actor();
  select * into v_cur from public.projects p
   where p.id = p_id and p.owner_id = v_owner and p.deleted_at is null and p.trashed_at is null and (p_allow is null or p.id = any (p_allow)) for update;
  if not found then raise exception 'not_found' using errcode = 'NXR01'; end if;
  if p_if_match is distinct from format('"project-v1-%s"', v_cur.version) then raise exception 'stale_version' using errcode = 'NXR01'; end if;
  perform nexora_rest.assert_no_open_conflict(v_owner, 'project', p_id);
  v_new := v_cur;
  if p_patch ? 'name' then v_new.name := p_patch ->> 'name'; end if;
  if p_patch ? 'sort_order' then v_new.sort_order := (p_patch ->> 'sort_order')::numeric; end if;
  if v_new.name is not distinct from v_cur.name and v_new.sort_order is not distinct from v_cur.sort_order then
    return jsonb_build_object('changed', false, 'row', nexora_rest.project_json(v_cur));   -- normalised and unchanged: no version bump
  end if;
  update public.projects p set name = v_new.name, sort_order = v_new.sort_order where p.id = v_cur.id returning * into v_new;
  return jsonb_build_object('changed', true, 'row', nexora_rest.project_json(v_new));
end $$;

create or replace function nexora_rest.project_delete(p_allow uuid[], p_id uuid, p_if_match text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_owner uuid; v_cur public.projects;
begin
  v_owner := nexora_rest.actor();
  select * into v_cur from public.projects p
   where p.id = p_id and p.owner_id = v_owner and p.deleted_at is null and p.trashed_at is null and (p_allow is null or p.id = any (p_allow)) for update;
  if not found then raise exception 'not_found' using errcode = 'NXR01'; end if;
  if p_if_match is distinct from format('"project-v1-%s"', v_cur.version) then raise exception 'stale_version' using errcode = 'NXR01'; end if;
  perform nexora_rest.assert_no_open_conflict(v_owner, 'project', p_id);
  if exists (select 1 from public.tasks t where t.owner_id = v_owner and t.project_id = p_id and t.deleted_at is null) then
    raise exception 'resource_not_empty' using errcode = 'NXR01';
  end if;
  if not exists (select 1 from public.projects p where p.owner_id = v_owner and p.deleted_at is null and p.trashed_at is null and p.id <> p_id) then
    raise exception 'last_project' using errcode = 'NXR01';   -- same rule as the desktop sidebar
  end if;
  update public.projects p set deleted_at = now() where p.id = p_id;
  return '{}'::jsonb;
end $$;

create or replace function nexora_rest.task_create(p_allow uuid[], p_client text, p_key text, p_hash bytea, p_input jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_owner uuid; v_idem jsonb; v_row public.tasks; v_proj uuid; v_parent uuid; v_sort numeric; v_status text; v_date date; v_time time;
begin
  v_owner := nexora_rest.actor();
  v_idem := nexora_rest.idem_begin(v_owner, p_client, 'tasks', p_key, p_hash);
  if v_idem is not null then
    perform 1 from public.tasks t
     where t.id = (v_idem ->> 'resource_id')::uuid and t.owner_id = v_owner and t.deleted_at is null and t.trashed_at is null and (p_allow is null or t.project_id = any (p_allow));
    if not found then raise exception 'not_found' using errcode = 'NXR01'; end if;
    return jsonb_build_object('replayed', true, 'row', v_idem -> 'response');
  end if;

  v_proj := (p_input ->> 'project_id')::uuid;
  perform 1 from public.projects p
   where p.id = v_proj and p.owner_id = v_owner and p.deleted_at is null and p.trashed_at is null and (p_allow is null or p.id = any (p_allow));
  if not found then raise exception 'not_found' using errcode = 'NXR01'; end if;

  v_date := case when p_input ? 'due_date' and jsonb_typeof(p_input -> 'due_date') <> 'null' then (p_input ->> 'due_date')::date end;
  v_time := case when p_input ? 'due_time' and jsonb_typeof(p_input -> 'due_time') <> 'null' then (p_input ->> 'due_time')::time end;
  if v_time is not null and v_date is null then raise exception 'due_time' using errcode = 'NXR02', detail = 'requires_due_date'; end if;

  v_parent := case when p_input ? 'parent_id' and jsonb_typeof(p_input -> 'parent_id') <> 'null' then (p_input ->> 'parent_id')::uuid end;
  if v_parent is not null then perform nexora_rest.assert_parent(v_owner, v_proj, v_parent, null); end if;

  v_sort := coalesce((p_input ->> 'sort_order')::numeric,
    (select coalesce(max(t.sort_order) + 1, 0) from public.tasks t
      where t.owner_id = v_owner and t.project_id = v_proj and t.parent_id is not distinct from v_parent and t.deleted_at is null));
  if v_sort > 2147483647 then raise exception 'sort_order' using errcode = 'NXR02', detail = 'out_of_range'; end if;
  v_status := coalesce(p_input ->> 'status', 'open');

  insert into public.tasks (owner_id, project_id, parent_id, title, notes, status, priority, due_date, due_time, sort_order, completed_at)
  values (v_owner, v_proj, v_parent, p_input ->> 'title', coalesce(p_input ->> 'notes', ''), v_status, coalesce(p_input ->> 'priority', 'none'),
          v_date, v_time, v_sort, case when v_status = 'done' then now() end)
  returning * into v_row;
  insert into nexora_rest.idempotency (owner_id, client_key, route, key, request_hash, resource_id, response)
    values (v_owner, p_client, 'tasks', p_key, p_hash, v_row.id, nexora_rest.task_json(v_row));
  return jsonb_build_object('replayed', false, 'row', nexora_rest.task_json(v_row));
end $$;

create or replace function nexora_rest.task_update(p_allow uuid[], p_id uuid, p_if_match text, p_patch jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_owner uuid; v_cur public.tasks; v_new public.tasks;
begin
  v_owner := nexora_rest.actor();
  select * into v_cur from public.tasks t
   where t.id = p_id and t.owner_id = v_owner and t.deleted_at is null and t.trashed_at is null and (p_allow is null or t.project_id = any (p_allow)) for update;
  if not found then raise exception 'not_found' using errcode = 'NXR01'; end if;
  if p_if_match is distinct from format('"task-v1-%s"', v_cur.version) then raise exception 'stale_version' using errcode = 'NXR01'; end if;
  perform nexora_rest.assert_no_open_conflict(v_owner, 'task', p_id);

  v_new := v_cur;
  if p_patch ? 'title' then v_new.title := p_patch ->> 'title'; end if;
  if p_patch ? 'notes' then v_new.notes := p_patch ->> 'notes'; end if;
  if p_patch ? 'priority' then v_new.priority := p_patch ->> 'priority'; end if;
  if p_patch ? 'sort_order' then v_new.sort_order := (p_patch ->> 'sort_order')::numeric; end if;
  if p_patch ? 'parent_id' then
    v_new.parent_id := case when jsonb_typeof(p_patch -> 'parent_id') = 'null' then null else (p_patch ->> 'parent_id')::uuid end;
    if v_new.parent_id is not null and v_new.parent_id is distinct from v_cur.parent_id then
      perform nexora_rest.assert_parent(v_owner, v_cur.project_id, v_new.parent_id, v_cur.id);
    end if;
  end if;
  if p_patch ? 'status' then
    v_new.status := p_patch ->> 'status';
    v_new.completed_at := case when v_new.status <> 'done' then null
                               when v_cur.status = 'done' and v_cur.completed_at is not null then v_cur.completed_at
                               else now() end;
  end if;
  -- Due date and time move together (plan section 3): a changed date keeps the time, a removed date removes it,
  -- an explicit time needs a date. Decided here, on the current row, in the same transaction.
  if p_patch ? 'due_date' then
    v_new.due_date := case when jsonb_typeof(p_patch -> 'due_date') = 'null' then null else (p_patch ->> 'due_date')::date end;
    if v_new.due_date is null then v_new.due_time := null; end if;
  end if;
  if p_patch ? 'due_time' then
    v_new.due_time := case when jsonb_typeof(p_patch -> 'due_time') = 'null' then null else (p_patch ->> 'due_time')::time end;
  end if;
  if v_new.due_time is not null and v_new.due_date is null then
    raise exception 'due_time' using errcode = 'NXR02', detail = 'requires_due_date';
  end if;
  if v_new.sort_order > 2147483647 then raise exception 'sort_order' using errcode = 'NXR02', detail = 'out_of_range'; end if;

  if (v_new.parent_id, v_new.title, v_new.notes, v_new.status, v_new.priority, v_new.due_date, v_new.due_time, v_new.sort_order, v_new.completed_at)
     is not distinct from
     (v_cur.parent_id, v_cur.title, v_cur.notes, v_cur.status, v_cur.priority, v_cur.due_date, v_cur.due_time, v_cur.sort_order, v_cur.completed_at) then
    return jsonb_build_object('changed', false, 'row', nexora_rest.task_json(v_cur));   -- normalised and unchanged: no version bump
  end if;
  update public.tasks t set parent_id = v_new.parent_id, title = v_new.title, notes = v_new.notes, status = v_new.status,
         priority = v_new.priority, due_date = v_new.due_date, due_time = v_new.due_time, sort_order = v_new.sort_order,
         completed_at = v_new.completed_at
   where t.id = v_cur.id returning * into v_new;
  return jsonb_build_object('changed', true, 'row', nexora_rest.task_json(v_new));
end $$;

create or replace function nexora_rest.task_delete(p_allow uuid[], p_id uuid, p_if_match text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_owner uuid; v_cur public.tasks;
begin
  v_owner := nexora_rest.actor();
  select * into v_cur from public.tasks t
   where t.id = p_id and t.owner_id = v_owner and t.deleted_at is null and t.trashed_at is null and (p_allow is null or t.project_id = any (p_allow)) for update;
  if not found then raise exception 'not_found' using errcode = 'NXR01'; end if;
  if p_if_match is distinct from format('"task-v1-%s"', v_cur.version) then raise exception 'stale_version' using errcode = 'NXR01'; end if;
  perform nexora_rest.assert_no_open_conflict(v_owner, 'task', p_id);
  if exists (select 1 from public.tasks c where c.owner_id = v_owner and c.parent_id = p_id and c.deleted_at is null) then
    raise exception 'resource_not_empty' using errcode = 'NXR01';
  end if;
  update public.tasks t set deleted_at = now() where t.id = p_id;
  return '{}'::jsonb;
end $$;

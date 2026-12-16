-- Recoverable Trash suite (ADR 0005; migration 20261215100000_nexora_trash.sql). Rollback-only.
-- Covers: capability, atomic trash with exact membership, restore with the same ids and archived state, rows trashed
-- earlier on their own staying in the Trash, parent-before-child restore, concurrent child/edit conflicts, replay and
-- idempotence, no edit/child/move under a trashed entity (older clients get edit_deleted), purge from the Trash, no
-- revival of tombstones, pull, resolution limits, ownership, malformed patches, and revoked direct writes.
begin;
\ir s2_helpers.sql
\ir s34_helpers.sql
create function pg_temp.v(eid uuid) returns bigint language sql as $f$ select coalesce((select version from public.tasks where id = eid), (select version from public.projects where id = eid)) $f$;
create function pg_temp.m(eid uuid) returns jsonb language sql as $f$ select jsonb_build_object('id', eid, 'base_version', pg_temp.v(eid)) $f$;
do $$
declare
  a uuid := pg_temp.u('aaaaaaaa', 1); b uuid := pg_temp.u('bbbbbbbb', 1);
  da1 uuid := pg_temp.u('d0000000', 1); da2 uuid := pg_temp.u('d0000000', 2); db1 uuid := pg_temp.u('d0000000', 3);
  p1 uuid := pg_temp.u('e1000000', 1); p2 uuid := pg_temp.u('e1000000', 2);
  t1 uuid := pg_temp.u('e2000000', 1); t2 uuid := pg_temp.u('e2000000', 2); t3 uuid := pg_temp.u('e2000000', 3);
  t4 uuid := pg_temp.u('e2000000', 4); t5 uuid := pg_temp.u('e2000000', 5); t9 uuid := pg_temp.u('e2000000', 9);
  tb uuid := pg_temp.u('e2000000', 20);
  bat1 uuid := pg_temp.u('b4000000', 1); bat2 uuid := pg_temp.u('b4000000', 2); bat3 uuid := pg_temp.u('b4000000', 3);
  bat4 uuid := pg_temp.u('b4000000', 4); bat5 uuid := pg_temp.u('b4000000', 5);
  r jsonb; r2 jsonb; n7 bigint; s0 bigint; pull jsonb; n int; opid uuid; tree jsonb; cid uuid;

  -- manifest helper: entries for the given ids at the given versions
begin
  perform pg_temp.mkuser(a); perform pg_temp.mkuser(b);
  r := pg_temp.reg(a, da1); perform pg_temp.reg(a, da2); perform pg_temp.reg(b, db1);
  perform pg_temp.assert('cap_register_advertises_trash', r -> 'features' ? 'trash' and r -> 'features' ? 'due_time');
  perform pg_temp.c(a, da1, 'project', p1, 'create', null, '{"name":"P"}');
  perform pg_temp.c(a, da1, 'task', t1, 'create', null, jsonb_build_object('project_id', p1, 'title', 'root'));
  perform pg_temp.c(a, da1, 'task', t2, 'create', null, jsonb_build_object('project_id', p1, 'parent_id', t1, 'title', 'child'));
  perform pg_temp.c(a, da1, 'task', t3, 'create', null, jsonb_build_object('project_id', p1, 'title', 'second root'));
  perform pg_temp.c(a, da1, 'task', t4, 'create', null, jsonb_build_object('project_id', p1, 'title', 'archived one'));
  perform pg_temp.c(a, da1, 'task', t4, 'update', 1, '{"status":"archived"}');   -- t4 v2, archived
  insert into public.projects(id, owner_id, name) values (p2, b, 'Bs project');
  insert into public.tasks(id, owner_id, project_id, title) values (tb, b, p2, 'Bs task');

  ---------------------------------------------------------------- trash one task tree (t1 + t2) atomically
  r := pg_temp.c(a, da1, 'task', t1, 'trash', 1, jsonb_build_object('batch_id', bat1, 'tree', jsonb_build_array(jsonb_build_object('id', t2, 'base_version', 1))));
  perform pg_temp.assert('tr_applied', r ->> 'status' = 'applied' and (r ->> 'tree_trashed')::int = 2);
  perform pg_temp.assert('tr_root_and_member_trashed_with_one_batch',
     (select count(*) from public.tasks where id in (t1, t2) and trashed_at is not null and trash_batch_id = bat1) = 2);
  perform pg_temp.assert('tr_not_a_tombstone', (select count(*) from public.tasks where id in (t1, t2) and deleted_at is not null) = 0);
  perform pg_temp.assert('tr_unrelated_task_untouched', (select trashed_at is null from public.tasks where id = t3));
  perform pg_temp.assert('tr_versions_bumped_and_field_versions_tracked', (select version = 2 and field_versions ? 'trashed_at' from public.tasks where id = t2));

  ---------------------------------------------------------------- a trashed entity accepts nothing from an older client
  r := pg_temp.c(a, da2, 'task', t2, 'update', 1, '{"title":"edited by an old client"}');
  perform pg_temp.assert('ed_update_of_trashed_is_edit_deleted', r ->> 'status' = 'conflict' and r -> 'conflict' ->> 'kind' = 'edit_deleted'
     and r -> 'conflict' -> 'server_value' ? 'trashed_at');
  perform pg_temp.assert('ed_nothing_changed', (select title = 'child' from public.tasks where id = t2));
  perform pg_temp.res(a, da2, (r ->> 'conflict_id')::uuid, 'resolved_server');
  perform pg_temp.assert('ed_create_under_trashed_parent_rejected', pg_temp.c(a, da2, 'task', t9, 'create', null,
     jsonb_build_object('project_id', p1, 'parent_id', t1, 'title', 'late')) ->> 'error_code' = 'parent_invalid');
  perform pg_temp.assert('ed_move_under_trashed_parent_rejected', pg_temp.c(a, da2, 'task', t3, 'update', 1,
     jsonb_build_object('parent_id', t1)) ->> 'error_code' = 'parent_invalid');
  perform pg_temp.assert('ed_empty_update_still_a_noop', pg_temp.c(a, da2, 'task', t2, 'update', pg_temp.v(t2), '{}') ->> 'status' = 'applied');

  ---------------------------------------------------------------- restore: same ids, nothing else
  r := pg_temp.c(a, da1, 'task', t1, 'restore', pg_temp.v(t1), jsonb_build_object('batch_id', bat1));
  perform pg_temp.assert('rs_applied', r ->> 'status' = 'applied' and (r ->> 'tree_restored')::int = 2);
  perform pg_temp.assert('rs_back_with_same_ids_and_parent', (select count(*) from public.tasks where id in (t1, t2) and trashed_at is null and trash_batch_id is null) = 2
     and (select parent_id = t1 from public.tasks where id = t2));
  perform pg_temp.assert('rs_repeat_is_a_noop', pg_temp.c(a, da1, 'task', t1, 'restore', pg_temp.v(t1), jsonb_build_object('batch_id', bat1)) ->> 'status' = 'applied');
  perform pg_temp.assert('rs_editable_again', pg_temp.c(a, da1, 'task', t2, 'update', pg_temp.v(t2), '{"title":"child again"}') ->> 'status' = 'applied');

  ---------------------------------------------------------------- project trash: members, archived state, earlier separate trash stays
  -- t3 is trashed on its own first (batch 2); then the whole project (batch 3) must NOT take it along.
  perform pg_temp.assert('pj_separate_trash_of_a_task', pg_temp.c(a, da1, 'task', t3, 'trash', pg_temp.v(t3), jsonb_build_object('batch_id', bat2, 'tree', '[]'::jsonb)) ->> 'status' = 'applied');
  r := pg_temp.c(a, da1, 'project', p1, 'trash', pg_temp.v(p1), jsonb_build_object('batch_id', bat3, 'tree', jsonb_build_array(
        pg_temp.m(t1), pg_temp.m(t2), pg_temp.m(t4))));
  perform pg_temp.assert('pj_applied_with_exact_count', r ->> 'status' = 'applied' and (r ->> 'tree_trashed')::int = 4);
  perform pg_temp.assert('pj_members_share_the_project_batch', (select count(*) from public.tasks where owner_id = a and trash_batch_id = bat3) = 3
     and (select trash_batch_id = bat3 from public.projects where id = p1));
  perform pg_temp.assert('pj_earlier_trash_keeps_its_batch', (select trash_batch_id = bat2 from public.tasks where id = t3));
  perform pg_temp.assert('pj_create_task_in_trashed_project_rejected', pg_temp.c(a, da2, 'task', t9, 'create', null,
     jsonb_build_object('project_id', p1, 'title', 'late')) ->> 'error_code' = 'parent_invalid');
  perform pg_temp.assert('pj_project_update_is_edit_deleted', pg_temp.c(a, da2, 'project', p1, 'update', pg_temp.v(p1), '{"name":"renamed"}') -> 'conflict' ->> 'kind' = 'edit_deleted');
  perform pg_temp.res(a, da2, pg_temp.open_conflict(p1), 'resolved_server');

  -- the earlier separately trashed task cannot come back while its project is in the Trash
  r := pg_temp.c(a, da1, 'task', t3, 'restore', pg_temp.v(t3), jsonb_build_object('batch_id', bat2));
  perform pg_temp.assert('pj_child_restore_needs_the_parent_first', r ->> 'status' = 'conflict' and r -> 'conflict' ->> 'kind' = 'parent_deleted');
  perform pg_temp.assert('pj_nothing_restored_by_the_conflict', (select trashed_at is not null from public.tasks where id = t3));
  perform pg_temp.assert('pj_restore_conflict_only_allows_use_server', pg_temp.res(a, da1, (r ->> 'conflict_id')::uuid, 'resolved_client') ->> 'error_code' = 'strategy_not_allowed');
  perform pg_temp.res(a, da1, (r ->> 'conflict_id')::uuid, 'resolved_server');

  r := pg_temp.c(a, da1, 'project', p1, 'restore', pg_temp.v(p1), jsonb_build_object('batch_id', bat3));
  perform pg_temp.assert('pj_restore_applied', r ->> 'status' = 'applied' and (r ->> 'tree_restored')::int = 4);
  perform pg_temp.assert('pj_restored_members_same_ids', (select count(*) from public.tasks where id in (t1, t2, t4) and trashed_at is null) = 3
     and (select trashed_at is null from public.projects where id = p1));
  perform pg_temp.assert('pj_archived_state_preserved', (select status = 'archived' from public.tasks where id = t4));
  perform pg_temp.assert('pj_earlier_trash_stays_in_the_trash', (select trashed_at is not null and trash_batch_id = bat2 from public.tasks where id = t3));
  -- now the parent is live: the earlier task comes back on its own
  perform pg_temp.assert('pj_then_child_restore_applied', pg_temp.c(a, da1, 'task', t3, 'restore', pg_temp.v(t3), jsonb_build_object('batch_id', bat2)) ->> 'status' = 'applied');

  ---------------------------------------------------------------- concurrent changes on another device
  -- device 2 adds a child between the manifest and the trash
  perform pg_temp.c(a, da2, 'task', t9, 'create', null, jsonb_build_object('project_id', p1, 'parent_id', t1, 'title', 'added elsewhere'));
  s0 := (select count(*) from public.tasks where trashed_at is not null);
  r := pg_temp.c(a, da1, 'task', t1, 'trash', pg_temp.v(t1), jsonb_build_object('batch_id', bat4, 'tree', jsonb_build_array(pg_temp.m(t2))));
  perform pg_temp.assert('cc_added_child_is_a_visible_conflict', r ->> 'status' = 'conflict' and r -> 'conflict' ->> 'kind' = 'parent_has_live_children'
     and r -> 'conflict' -> 'server_value' -> 'live_children' = jsonb_build_array(t9));
  perform pg_temp.assert('cc_no_partial_trash', (select count(*) from public.tasks where trashed_at is not null) = s0);
  perform pg_temp.assert('cc_trash_conflicts_only_allow_use_server', pg_temp.res(a, da1, (r ->> 'conflict_id')::uuid, 'resolved_client') ->> 'error_code' = 'strategy_not_allowed');
  perform pg_temp.assert('cc_merged_not_allowed_either', pg_temp.res(a, da1, (r ->> 'conflict_id')::uuid, 'resolved_merged', '{"title":"x"}') ->> 'error_code' = 'strategy_not_allowed');
  perform pg_temp.res(a, da1, (r ->> 'conflict_id')::uuid, 'resolved_server');
  -- device 2 edits a member after the manifest basis
  tree := jsonb_build_array(pg_temp.m(t2), pg_temp.m(t9));
  n := pg_temp.v(t1);
  perform pg_temp.c(a, da2, 'task', t2, 'update', pg_temp.v(t2), '{"title":"edited elsewhere"}');
  r := pg_temp.c(a, da1, 'task', t1, 'trash', n, jsonb_build_object('batch_id', bat4, 'tree', tree));
  perform pg_temp.assert('cc_edited_member_is_delete_edited', r -> 'conflict' ->> 'kind' = 'delete_edited' and r -> 'conflict' -> 'server_value' -> 'edited' -> 0 ->> 'id' = t2::text);
  perform pg_temp.res(a, da1, (r ->> 'conflict_id')::uuid, 'resolved_server');
  -- a stale root base version
  tree := jsonb_build_array(pg_temp.m(t2), pg_temp.m(t9));
  perform pg_temp.c(a, da2, 'task', t1, 'update', pg_temp.v(t1), '{"title":"root edited elsewhere"}');
  r := pg_temp.c(a, da1, 'task', t1, 'trash', n, jsonb_build_object('batch_id', bat4, 'tree', tree));
  perform pg_temp.assert('cc_stale_root_is_delete_edited', r -> 'conflict' ->> 'kind' = 'delete_edited');
  perform pg_temp.res(a, da1, (r ->> 'conflict_id')::uuid, 'resolved_server');
  perform pg_temp.assert('cc_still_nothing_trashed', (select count(*) from public.tasks where trashed_at is not null) = s0);
  -- with the current versions it goes through, and the other device's child is in the exact membership
  r := pg_temp.c(a, da1, 'task', t1, 'trash', pg_temp.v(t1), jsonb_build_object('batch_id', bat4, 'tree', jsonb_build_array(pg_temp.m(t2), pg_temp.m(t9))));
  perform pg_temp.assert('cc_current_manifest_applied', r ->> 'status' = 'applied' and (r ->> 'tree_trashed')::int = 3);

  ---------------------------------------------------------------- replay and idempotence
  opid := pg_temp.nid(); n7 := pg_temp.v(t1);
  r := pg_temp.one(a, da1, pg_temp.op(opid, 'task', t1, 'restore', n7, jsonb_build_object('batch_id', bat4)));
  r2 := pg_temp.one(a, da1, pg_temp.op(opid, 'task', t1, 'restore', 1, jsonb_build_object('batch_id', bat4)));
  perform pg_temp.assert('rp_restore_applied', r ->> 'status' = 'applied' and (r ->> 'tree_restored')::int = 3);
  perform pg_temp.assert('rp_other_hash_for_the_same_operation_id_is_rejected', r2 ->> 'error_code' = 'operation_id_reuse');
  perform pg_temp.assert('rp_same_hash_replays', pg_temp.one(a, da1, pg_temp.op(opid, 'task', t1, 'restore', n7, jsonb_build_object('batch_id', bat4))) ->> 'replayed' = 'true');
  r := pg_temp.c(a, da1, 'task', t1, 'trash', pg_temp.v(t1), jsonb_build_object('batch_id', bat5, 'tree', jsonb_build_array(pg_temp.m(t2), pg_temp.m(t9))));
  perform pg_temp.assert('rp_trash_applied_again', r ->> 'status' = 'applied');
  perform pg_temp.assert('rp_trash_again_with_the_same_batch_is_a_noop', pg_temp.c(a, da1, 'task', t1, 'trash', pg_temp.v(t1), jsonb_build_object('batch_id', bat5, 'tree', '[]'::jsonb)) ->> 'status' = 'applied');
  r := pg_temp.c(a, da1, 'task', t1, 'trash', pg_temp.v(t1), jsonb_build_object('batch_id', bat4, 'tree', '[]'::jsonb));
  perform pg_temp.assert('rp_trash_under_another_batch_conflicts', r -> 'conflict' ->> 'kind' = 'edit_deleted');
  perform pg_temp.res(a, da1, (r ->> 'conflict_id')::uuid, 'resolved_server');
  perform pg_temp.assert('rp_restore_with_a_foreign_batch_is_invalid', pg_temp.c(a, da1, 'task', t1, 'restore', pg_temp.v(t1), jsonb_build_object('batch_id', bat4)) ->> 'error_code' = 'invalid_patch');

  ---------------------------------------------------------------- purge (existing delete) from the Trash; tombstones are never undone
  -- t1 (batch 5) is in the Trash with t2, t9. Purge t2 alone first.
  perform pg_temp.assert('pg_purge_one_trashed_task', pg_temp.c(a, da1, 'task', t2, 'delete', pg_temp.v(t2), '{}') ->> 'status' = 'applied');
  perform pg_temp.assert('pg_purged_is_a_tombstone', (select deleted_at is not null and trashed_at is not null from public.tasks where id = t2));
  r := pg_temp.c(a, da1, 'task', t2, 'restore', pg_temp.v(t2), jsonb_build_object('batch_id', bat5));
  perform pg_temp.assert('pg_restore_of_a_purged_entity_is_edit_deleted', r -> 'conflict' ->> 'kind' = 'edit_deleted');
  perform pg_temp.assert('pg_recreate_copy_not_allowed_for_restore', pg_temp.res(a, da1, (r ->> 'conflict_id')::uuid, 'recreate_copy', jsonb_build_object('new_entity_id', pg_temp.u('e2000000', 77))) ->> 'error_code' = 'strategy_not_allowed');
  perform pg_temp.res(a, da1, (r ->> 'conflict_id')::uuid, 'resolved_server');
  -- restoring the root skips the purged member: it is not revived
  r := pg_temp.c(a, da1, 'task', t1, 'restore', pg_temp.v(t1), jsonb_build_object('batch_id', bat5));
  perform pg_temp.assert('pg_restore_skips_the_purged_member', r ->> 'status' = 'applied' and (r ->> 'tree_restored')::int = 2
     and (select deleted_at is not null from public.tasks where id = t2) and (select trashed_at is null from public.tasks where id = t1));
  -- purge the whole project from the Trash: trash first, then delete with a manifest of everything not yet deleted
  r := pg_temp.c(a, da1, 'project', p1, 'trash', pg_temp.v(p1), jsonb_build_object('batch_id', pg_temp.u('b4000000', 6), 'tree', (
         select jsonb_agg(pg_temp.m(t.id)) from public.tasks t where t.project_id = p1 and t.deleted_at is null and t.trashed_at is null)));
  perform pg_temp.assert('pg_project_trashed_again', r ->> 'status' = 'applied');
  r := pg_temp.c(a, da1, 'project', p1, 'delete', pg_temp.v(p1), jsonb_build_object('tree', (
         select jsonb_agg(pg_temp.m(t.id)) from public.tasks t where t.project_id = p1 and t.deleted_at is null)));
  perform pg_temp.assert('pg_project_purge_applied', r ->> 'status' = 'applied');
  perform pg_temp.assert('pg_everything_is_tombstoned', (select count(*) from public.tasks where project_id = p1 and deleted_at is null) = 0
     and (select deleted_at is not null from public.projects where id = p1));
  r := pg_temp.c(a, da1, 'project', p1, 'restore', pg_temp.v(p1), jsonb_build_object('batch_id', pg_temp.u('b4000000', 6)));
  perform pg_temp.assert('pg_purged_project_cannot_be_restored', r -> 'conflict' ->> 'kind' = 'edit_deleted'
     and (select count(*) from public.tasks where project_id = p1 and deleted_at is null) = 0);
  perform pg_temp.res(a, da1, (r ->> 'conflict_id')::uuid, 'resolved_server');

  ---------------------------------------------------------------- pull carries the state
  perform pg_temp.c(a, da1, 'project', pg_temp.u('e1000000', 5), 'create', null, '{"name":"Pull"}');
  perform pg_temp.c(a, da1, 'task', pg_temp.u('e2000000', 40), 'create', null, jsonb_build_object('project_id', pg_temp.u('e1000000', 5), 'title', 'pulled'));
  s0 := pg_temp.maxseq(a);
  perform pg_temp.c(a, da1, 'task', pg_temp.u('e2000000', 40), 'trash', 1, jsonb_build_object('batch_id', pg_temp.u('b4000000', 7), 'tree', '[]'::jsonb));
  pull := pg_temp.pull_all(a, da2, s0);
  perform pg_temp.assert('pl_pull_shows_trashed_at_and_batch', exists (select 1 from jsonb_array_elements(pull -> 'changes') c
     where c -> 'row' ->> 'id' = pg_temp.u('e2000000', 40)::text and c -> 'row' ->> 'trashed_at' is not null
       and c -> 'row' ->> 'trash_batch_id' = pg_temp.u('b4000000', 7)::text));
  s0 := pg_temp.maxseq(a);
  perform pg_temp.c(a, da1, 'task', pg_temp.u('e2000000', 40), 'restore', 2, jsonb_build_object('batch_id', pg_temp.u('b4000000', 7)));
  pull := pg_temp.pull_all(a, da2, s0);
  perform pg_temp.assert('pl_pull_shows_the_restore', exists (select 1 from jsonb_array_elements(pull -> 'changes') c
     where c -> 'row' ->> 'id' = pg_temp.u('e2000000', 40)::text and c -> 'row' -> 'trashed_at' = 'null'::jsonb and c -> 'row' -> 'trash_batch_id' = 'null'::jsonb));

  ---------------------------------------------------------------- ownership and shape
  perform pg_temp.assert('sh_foreign_entity_not_found', pg_temp.c(a, da1, 'task', tb, 'trash', 1, jsonb_build_object('batch_id', bat1, 'tree', '[]'::jsonb)) ->> 'error_code' = 'not_found');
  perform pg_temp.assert('sh_foreign_entity_restore_not_found', pg_temp.c(a, da1, 'task', tb, 'restore', 1, jsonb_build_object('batch_id', bat1)) ->> 'error_code' = 'not_found');
  perform pg_temp.assert('sh_other_user_cannot_trash', pg_temp.c(b, db1, 'task', pg_temp.u('e2000000', 40), 'trash', 1, jsonb_build_object('batch_id', bat1, 'tree', '[]'::jsonb)) ->> 'error_code' = 'not_found');
  perform pg_temp.assert('sh_trash_without_tree', pg_temp.c(a, da1, 'task', pg_temp.u('e2000000', 40), 'trash', 3, jsonb_build_object('batch_id', bat1)) ->> 'error_code' = 'invalid_op');
  perform pg_temp.assert('sh_restore_with_a_tree', pg_temp.c(a, da1, 'task', pg_temp.u('e2000000', 40), 'restore', 3, jsonb_build_object('batch_id', bat1, 'tree', '[]'::jsonb)) ->> 'error_code' = 'invalid_op');
  perform pg_temp.assert('sh_batch_id_not_a_string', pg_temp.c(a, da1, 'task', pg_temp.u('e2000000', 40), 'trash', 3, '{"batch_id":5,"tree":[]}') ->> 'error_code' = 'invalid_op');
  perform pg_temp.assert('sh_batch_id_not_a_uuid', pg_temp.c(a, da1, 'task', pg_temp.u('e2000000', 40), 'trash', 3, '{"batch_id":"x","tree":[]}') ->> 'error_code' = 'invalid_patch');
  perform pg_temp.assert('sh_tree_lists_the_root', pg_temp.c(a, da1, 'task', pg_temp.u('e2000000', 40), 'trash', 3,
     jsonb_build_object('batch_id', bat1, 'tree', jsonb_build_array(jsonb_build_object('id', pg_temp.u('e2000000', 40), 'base_version', 1)))) ->> 'error_code' = 'invalid_patch');
  perform pg_temp.assert('sh_tree_lists_a_task_outside', pg_temp.c(a, da1, 'task', pg_temp.u('e2000000', 40), 'trash', 3,
     jsonb_build_object('batch_id', bat1, 'tree', jsonb_build_array(jsonb_build_object('id', t3, 'base_version', 1)))) ->> 'error_code' = 'invalid_patch');
  perform pg_temp.assert('sh_trash_needs_a_base_version', pg_temp.c(a, da1, 'task', pg_temp.u('e2000000', 40), 'trash', null, jsonb_build_object('batch_id', bat1, 'tree', '[]'::jsonb)) ->> 'error_code' = 'invalid_op');
  perform pg_temp.assert('sh_trash_cannot_create', pg_temp.c(a, da1, 'task', pg_temp.u('e2000000', 41), 'create', null, '{"project_id":"x","title":"t","trashed_at":"2026-01-01"}') ->> 'error_code' = 'invalid_patch');
  perform pg_temp.assert('sh_update_cannot_set_trashed_at', pg_temp.c(a, da1, 'task', pg_temp.u('e2000000', 40), 'update', 3, '{"trashed_at":"2026-01-01T00:00:00Z"}') ->> 'error_code' = 'invalid_patch');
  perform pg_temp.assert('sh_trashed_at_and_batch_are_a_pair', (select count(*) from public.tasks where (trashed_at is null) <> (trash_batch_id is null)) = 0);

  ---------------------------------------------------------------- an unknown op type is still rejected, direct writes stay revoked
  perform pg_temp.assert('sh_unknown_op_type_rejected', pg_temp.c(a, da1, 'task', t3, 'purge', 1, '{}') ->> 'error_code' = 'invalid_op');
  r := pg_temp.rpc(a, format('update public.tasks set trashed_at = now(), trash_batch_id = %L where id = %L returning to_jsonb(tasks)', bat1, t3));
  perform pg_temp.assert('sh_direct_write_of_trash_columns_is_denied', r ? 'error');

  select count(*) into n from _r;
  raise notice 'assertions=%', n;
end $$;
select 'Trash suite: ' || count(*) || ' assertions passed' from _r;
rollback;

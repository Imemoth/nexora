// REST API v1 x desktop Trash (ADR 0005). The two contracts meet in the same rows; this file pins how.
// Decision under test: a TRASHED row is invisible to REST exactly like a tombstone (reads 404 / absent from lists, writes and
// deletes 404, nothing is created under it), REST never changes trashed_at (so REST can never revive or trash anything), and
// REST DELETE stays the permanent tombstone. The desktop side is driven through the real sync RPCs (see support/desktop.ts).
import { after, before, describe, test } from 'node:test';
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { buildWorld, type Res, type World } from '../support/world.ts';
import { seedProject, seedTask, seedUser, mintToken } from '../support/seed.ts';
import { desktop } from '../support/desktop.ts';

let w: World;
let ALL: string;
before(async () => { w = await buildWorld(); ALL = w.tokens.all!; });
after(async () => { await w.close(); });

const key = () => ({ 'idempotency-key': randomUUID() });
const ifm = (tag: string) => ({ 'if-match': tag });
const code = (r: Res) => r.json?.code;
const row = async (table: 'projects' | 'tasks', id: string) =>
  (await w.db.admin.query(`select version, title_or_name, deleted_at, trashed_at, trash_batch_id from (select version, ${table === 'tasks' ? 'title' : 'name'} as title_or_name, deleted_at, trashed_at, trash_batch_id, id from public.${table}) x where id = $1`, [id])).rows[0];

async function newProject(name = 'Lomtár teszt projekt') {
  const r = await w.call('POST', '/v1/projects', { token: ALL, headers: key(), body: { name } });
  assert.equal(r.status, 201, r.text);
  return r.json as { id: string; version: string };
}
async function newTask(project: string, extra: Record<string, unknown> = {}) {
  const r = await w.call('POST', '/v1/tasks', { token: ALL, headers: key(), body: { project_id: project, title: 'Lomtár teszt feladat', ...extra } });
  assert.equal(r.status, 201, r.text);
  return { ...r.json, etag: r.headers.get('etag')! } as { id: string; version: string; etag: string; [k: string]: any };
}
const dt = () => desktop(w.db.admin, w.ids.a!);

describe('a trashed row is invisible to REST reads', () => {
  test('a trashed task: GET 404, not in any list, not under its parent; restore brings it back with the same id', async () => {
    const p = await newProject();
    const parent = await newTask(p.id, { title: 'szülő' });
    const child = await newTask(p.id, { title: 'gyerek', parent_id: parent.id });
    const d = dt();
    const t = await d.trash('task', parent.id, Number(parent.version), [{ id: child.id, base_version: Number(child.version) }]);
    assert.equal(t.status, 'applied');
    for (const id of [parent.id, child.id]) assert.equal((await w.get(`/v1/tasks/${id}`, { token: ALL })).status, 404, id);
    const list = await w.get(`/v1/tasks?project_id=${p.id}`, { token: ALL });
    assert.deepEqual(list.json.data, []);
    assert.deepEqual((await w.get(`/v1/tasks?parent_id=${parent.id}`, { token: ALL })).json.data, []);
    const back = await d.restore('task', parent.id, t.applied_version, t.batch);
    assert.equal(back.status, 'applied');
    const again = await w.get(`/v1/tasks/${child.id}`, { token: ALL });
    assert.equal(again.status, 200);
    assert.equal(again.json.title, 'gyerek');
    assert.equal(again.json.parent_id, parent.id);
    assert.equal((await w.get(`/v1/tasks?project_id=${p.id}`, { token: ALL })).json.data.length, 2);
  });

  test('a trashed project (with its tasks): project and tasks 404 and absent from lists; restore returns them all', async () => {
    const p = await newProject('Lomtárba kerülő projekt');
    const t1 = await newTask(p.id);
    const t2 = await newTask(p.id);
    const d = dt();
    const tr = await d.trash('project', p.id, Number(p.version), [t1, t2].map((t) => ({ id: t.id, base_version: Number(t.version) })));
    assert.equal(tr.status, 'applied');
    assert.equal((await w.get(`/v1/projects/${p.id}`, { token: ALL })).status, 404);
    assert.ok(!(await w.get('/v1/projects?limit=100', { token: ALL })).json.data.some((x: { id: string }) => x.id === p.id));
    assert.equal((await w.get(`/v1/tasks/${t1.id}`, { token: ALL })).status, 404);
    assert.deepEqual((await w.get(`/v1/tasks?project_id=${p.id}`, { token: ALL })).json.data, []);
    assert.equal((await d.restore('project', p.id, tr.applied_version, tr.batch)).status, 'applied');
    assert.equal((await w.get(`/v1/projects/${p.id}`, { token: ALL })).status, 200);
    assert.equal((await w.get(`/v1/tasks?project_id=${p.id}`, { token: ALL })).json.data.length, 2);
  });
});

describe('REST writes never touch, create under, or revive a trashed row', () => {
  test('PATCH / PUT / DELETE of a trashed task are 404; the row is unchanged, still trashed, and restorable afterwards', async () => {
    const p = await newProject();
    const t = await newTask(p.id, { title: 'marad' });
    const d = dt();
    const tr = await d.trash('task', t.id, Number(t.version));
    const before = await row('tasks', t.id);
    const tag = `"task-v1-${tr.applied_version}"`;
    assert.equal((await w.call('PATCH', `/v1/tasks/${t.id}`, { token: ALL, headers: ifm(tag), body: { title: 'REST' } })).status, 404);
    assert.equal((await w.call('PUT', `/v1/tasks/${t.id}`, { token: ALL, headers: ifm(tag), body: { title: 'REST', status: 'open', priority: 'none', notes: '', sort_order: 0, parent_id: null, due_date: null, due_time: null } })).status, 404);
    assert.equal((await w.call('DELETE', `/v1/tasks/${t.id}`, { token: ALL, headers: ifm(tag) })).status, 404);
    assert.deepEqual(await row('tasks', t.id), before, 'no REST call changed the trashed row');
    assert.equal((await row('tasks', t.id)).deleted_at, null, 'REST DELETE did not turn the trashed row into a tombstone');
    assert.equal((await d.restore('task', t.id, tr.applied_version, tr.batch)).status, 'applied', 'the desktop can still restore it');
    assert.equal((await w.get(`/v1/tasks/${t.id}`, { token: ALL })).json.title, 'marad');
  });

  test('PATCH / DELETE of a trashed project are 404 and leave it restorable', async () => {
    const p = await newProject();
    const d = dt();
    const tr = await d.trash('project', p.id, Number(p.version));
    const tag = `"project-v1-${tr.applied_version}"`;
    assert.equal((await w.call('PATCH', `/v1/projects/${p.id}`, { token: ALL, headers: ifm(tag), body: { name: 'REST' } })).status, 404);
    assert.equal((await w.call('DELETE', `/v1/projects/${p.id}`, { token: ALL, headers: ifm(tag) })).status, 404);
    assert.equal((await row('projects', p.id)).deleted_at, null);
    assert.equal((await d.restore('project', p.id, tr.applied_version, tr.batch)).status, 'applied');
  });

  test('nothing can be created in a trashed project or under a trashed task, and a task cannot be moved under one', async () => {
    const p = await newProject();
    const parent = await newTask(p.id, { title: 'szülő' });
    const other = await newTask(p.id, { title: 'másik' });
    const d = dt();
    const trParent = await d.trash('task', parent.id, Number(parent.version));
    const under = await w.call('POST', '/v1/tasks', { token: ALL, headers: key(), body: { project_id: p.id, title: 'alá', parent_id: parent.id } });
    assert.equal(under.status, 422, under.text);
    const move = await w.call('PATCH', `/v1/tasks/${other.id}`, { token: ALL, headers: ifm(other.etag), body: { parent_id: parent.id } });
    assert.equal(move.status, 422, move.text);
    assert.equal((await d.restore('task', parent.id, trParent.applied_version, trParent.batch)).status, 'applied');
    const p2 = await newProject();
    const trP = await d.trash('project', p2.id, Number(p2.version));
    const inProject = await w.call('POST', '/v1/tasks', { token: ALL, headers: key(), body: { project_id: p2.id, title: 'be' } });
    assert.equal(inProject.status, 404, inProject.text);
    assert.equal(await w.db.admin.query('select 1 from public.tasks where project_id = $1', [p2.id]).then((r) => r.rowCount), 0);
    assert.equal((await d.restore('project', p2.id, trP.applied_version, trP.batch)).status, 'applied');
  });

  test('replaying an Idempotency-Key POST whose resource is now trashed is 404, like a deleted one; after restore it replays again', async () => {
    const p = await newProject();
    const h = key();
    const first = await w.call('POST', '/v1/tasks', { token: ALL, headers: h, body: { project_id: p.id, title: 'replay' } });
    assert.equal(first.status, 201);
    const d = dt();
    const tr = await d.trash('task', first.json.id, Number(first.json.version));
    assert.equal((await w.call('POST', '/v1/tasks', { token: ALL, headers: h, body: { project_id: p.id, title: 'replay' } })).status, 404);
    await d.restore('task', first.json.id, tr.applied_version, tr.batch);
    const again = await w.call('POST', '/v1/tasks', { token: ALL, headers: h, body: { project_id: p.id, title: 'replay' } });
    assert.ok([200, 201].includes(again.status), String(again.status));
    assert.equal(again.json.id, first.json.id);
  });
});

describe('REST DELETE stays the permanent tombstone', () => {
  test('a live task is tombstoned (deleted_at, never trashed_at); the desktop cannot restore it', async () => {
    const p = await newProject();
    const t = await newTask(p.id);
    assert.equal((await w.call('DELETE', `/v1/tasks/${t.id}`, { token: ALL, headers: ifm(t.etag) })).status, 204);
    const r = await row('tasks', t.id);
    assert.notEqual(r.deleted_at, null);
    assert.equal(r.trashed_at, null);
    assert.equal(r.trash_batch_id, null);
    const d = dt();
    const res = await d.restore('task', t.id, Number(r.version), randomUUID());
    const still = await row('tasks', t.id);
    assert.notEqual(still.deleted_at, null, `tombstones are never undone (restore answered ${JSON.stringify(res).slice(0, 120)})`);
    assert.equal((await w.get(`/v1/tasks/${t.id}`, { token: ALL })).status, 404);
  });
});

describe('emptiness and last-project rules count trashed rows correctly', () => {
  test('a project whose only task is trashed is NOT empty (409), a task whose only child is trashed is NOT empty (409)', async () => {
    const p = await newProject();
    const keep = await newProject();   // so the last_project rule is not what answers
    const t = await newTask(p.id);
    const d = dt();
    const tr = await d.trash('task', t.id, Number(t.version));
    const pTag = `"project-v1-${(await row('projects', p.id)).version}"`;
    const r = await w.call('DELETE', `/v1/projects/${p.id}`, { token: ALL, headers: ifm(pTag) });
    assert.equal(r.status, 409, r.text);
    assert.equal(code(r), 'resource_not_empty');
    assert.equal((await d.restore('task', t.id, tr.applied_version, tr.batch)).status, 'applied');
    // a trashed child blocks deleting its parent
    const parent = await newTask(keep.id, { title: 'szülő' });
    const child = await newTask(keep.id, { title: 'gyerek', parent_id: parent.id });
    const trc = await d.trash('task', child.id, Number(child.version));
    const del = await w.call('DELETE', `/v1/tasks/${parent.id}`, { token: ALL, headers: ifm(parent.etag) });
    assert.equal(del.status, 409, del.text);
    assert.equal(code(del), 'resource_not_empty');
    assert.equal((await d.restore('task', child.id, trc.applied_version, trc.batch)).status, 'applied');
  });

  test('a trashed project does not count as "another live project": deleting the only live one is 409 last_project', async () => {
    const owner = await seedUser(w.db.admin);
    const tok = (await mintToken(w.db.admin, owner, { scopes: ['projects:read', 'projects:write', 'projects:delete', 'tasks:read', 'tasks:write', 'tasks:delete'] })).token;
    const a = await seedProject(w.db.admin, owner, 'A');
    const b = await seedProject(w.db.admin, owner, 'B');
    const d = desktop(w.db.admin, owner);
    const trB = await d.trash('project', b, 1);
    assert.equal(trB.status, 'applied');
    const r = await w.call('DELETE', `/v1/projects/${a}`, { token: tok, headers: ifm('"project-v1-1"') });
    assert.equal(r.status, 409, r.text);
    assert.equal(code(r), 'last_project');
    assert.equal((await d.restore('project', b, trB.applied_version, trB.batch)).status, 'applied');
    assert.equal((await w.call('DELETE', `/v1/projects/${a}`, { token: tok, headers: ifm('"project-v1-1"') })).status, 204, 'with B restored, A is deletable');
  });
});

describe('both directions through the sync protocol', () => {
  test('REST create / patch / delete are pulled by the desktop; desktop edit and trash / restore are seen by REST with fresh ETags', async () => {
    const owner = await seedUser(w.db.admin);
    const tok = (await mintToken(w.db.admin, owner, { scopes: ['projects:read', 'projects:write', 'projects:delete', 'tasks:read', 'tasks:write', 'tasks:delete'] })).token;
    const d = desktop(w.db.admin, owner);
    const base = await d.pull(0);
    const P = await w.call('POST', '/v1/projects', { token: tok, headers: key(), body: { name: 'REST-ből' } });
    const T = await w.call('POST', '/v1/tasks', { token: tok, headers: key(), body: { project_id: P.json.id, title: 'REST feladat' } });
    const pulled1 = await d.pull(base.next_cursor);
    assert.ok(pulled1.changes.some((c) => c.entity_type === 'task' && c.row.id === T.json.id && c.row.title === 'REST feladat'), 'REST create reaches the desktop');
    const patched = await w.call('PATCH', `/v1/tasks/${T.json.id}`, { token: tok, headers: ifm(T.headers.get('etag')!), body: { title: 'REST módosította' } });
    assert.equal(patched.status, 200);
    const pulled2 = await d.pull(pulled1.next_cursor);
    const ch = pulled2.changes.find((c) => c.row.id === T.json.id);
    assert.equal(ch?.row.title, 'REST módosította', 'REST patch reaches the desktop');
    assert.equal(ch?.row.trashed_at, null, 'a REST write never sets trashed_at');
    // desktop edit -> REST
    const ed = await d.update('task', T.json.id, Number(patched.json.version), { title: 'Asztali módosítás' });
    assert.equal(ed.status, 'applied');
    const seen = await w.get(`/v1/tasks/${T.json.id}`, { token: tok });
    assert.equal(seen.json.title, 'Asztali módosítás');
    assert.equal(seen.headers.get('etag'), `"task-v1-${ed.applied_version}"`);
    // the old ETag is stale for REST
    assert.equal((await w.call('PATCH', `/v1/tasks/${T.json.id}`, { token: tok, headers: ifm(patched.headers.get('etag')!), body: { title: 'x' } })).status, 412);
    // desktop trash -> REST 404; desktop restore -> REST 200 with a NEW ETag that works
    const tr = await d.trash('task', T.json.id, ed.applied_version);
    assert.equal((await w.get(`/v1/tasks/${T.json.id}`, { token: tok })).status, 404);
    const rs = await d.restore('task', T.json.id, tr.applied_version, tr.batch);
    const restored = await w.get(`/v1/tasks/${T.json.id}`, { token: tok });
    assert.equal(restored.status, 200);
    assert.equal(restored.headers.get('etag'), `"task-v1-${rs.applied_version}"`);
    assert.equal(restored.json.title, 'Asztali módosítás');
    const ok = await w.call('PATCH', `/v1/tasks/${T.json.id}`, { token: tok, headers: ifm(restored.headers.get('etag')!), body: { title: 'REST a visszaállítás után' } });
    assert.equal(ok.status, 200, ok.text);
    // REST delete -> desktop sees the tombstone
    const cur = await d.pull(0);
    const before = cur.next_cursor;
    assert.equal((await w.call('DELETE', `/v1/tasks/${T.json.id}`, { token: tok, headers: ifm(ok.headers.get('etag')!) })).status, 204);
    const tomb = (await d.pull(before)).changes.find((c) => c.row.id === T.json.id);
    assert.notEqual(tomb?.row.deleted_at, null, 'REST delete is a tombstone for the desktop');
  });

  test('a desktop purge of a trashed row (delete op) is the only way out: REST then still 404s, and the row is a tombstone', async () => {
    const p = await newProject();
    const t = await newTask(p.id);
    const d = dt();
    const tr = await d.trash('task', t.id, Number(t.version));
    const pu = await d.purge('task', t.id, tr.applied_version);
    assert.equal(pu.status, 'applied');
    assert.notEqual((await row('tasks', t.id)).deleted_at, null);
    assert.equal((await w.get(`/v1/tasks/${t.id}`, { token: ALL })).status, 404);
  });
});

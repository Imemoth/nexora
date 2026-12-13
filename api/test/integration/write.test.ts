// REST API v1, round 2: POST / PUT / PATCH / DELETE on projects and tasks. Real HTTP semantics through the request handler,
// real PostgreSQL (disposable, built from the repository migrations), synthetic data only.
import { after, before, describe, test } from 'node:test';
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { componentValidator, loadContract } from '../support/contract.ts';
import { buildWorld, type Res, type World } from '../support/world.ts';
import { seedProject, seedUser } from '../support/seed.ts';
import { mintToken } from '../support/seed.ts';

const doc = loadContract();
const validate = { Project: componentValidator(doc, 'Project'), Task: componentValidator(doc, 'Task'), Problem: componentValidator(doc, 'Problem') };
const conforms = (v: unknown, name: keyof typeof validate) => assert.equal(validate[name](v), null, `${name} violates the contract`);

let w: World;
let RW: string;   // account A: read + write
let ALL: string;  // account A: everything
before(async () => { w = await buildWorld(); RW = w.tokens.rw!; ALL = w.tokens.all!; });
after(async () => { await w.close(); });

const key = () => ({ 'idempotency-key': randomUUID() });
const code = (r: Res) => r.json?.code;
const fields = (r: Res) => (r.json?.errors ?? []).map((e: { field: string; code: string }) => `${e.field}:${e.code}`).sort();
const count = async (table: 'projects' | 'tasks', where = 'true', params: unknown[] = []) =>
  Number((await w.db.admin.query(`select count(*) from public.${table} where ${where}`, params)).rows[0].count);

async function newProject(name = 'Írási teszt projekt', token = RW) {
  const r = await w.call('POST', '/v1/projects', { token, headers: key(), body: { name } });
  assert.equal(r.status, 201, r.text);
  return r.json as { id: string; version: string; name: string; sort_order: number };
}
async function newTask(project: string, extra: Record<string, unknown> = {}, token = RW) {
  const r = await w.call('POST', '/v1/tasks', { token, headers: key(), body: { project_id: project, title: 'Teszt feladat', ...extra } });
  assert.equal(r.status, 201, r.text);
  return { ...r.json, etag: r.headers.get('etag')! } as { id: string; version: string; etag: string; [k: string]: any };
}
const ifm = (tag: string) => ({ 'if-match': tag });

describe('permissions and preconditions of every write', () => {
  test('a write needs its write scope AND the matching read scope; a delete needs only the delete scope', async () => {
    const p = await newProject();
    const body = { name: 'x' };
    for (const t of ['full', 'writeOnly', 'deleteOnly', 'tasksOnly']) {
      const r = await w.call('POST', '/v1/projects', { token: w.tokens[t]!, headers: key(), body });
      assert.equal(r.status, 403, `POST as ${t}`);
      assert.equal(code(r), 'insufficient_scope');
      conforms(r.json, 'Problem');
    }
    const t = await newTask(p.id);
    assert.equal((await w.call('PATCH', `/v1/tasks/${t.id}`, { token: w.tokens.writeOnly!, headers: ifm(t.etag), body: { title: 'y' } })).status, 403);
    assert.equal((await w.call('PUT', `/v1/projects/${p.id}`, { token: w.tokens.full!, headers: ifm('"project-v1-1"'), body: { name: 'y', sort_order: 0 } })).status, 403);
    // delete: the delete scope alone is enough, read is not needed
    const del = await w.call('DELETE', `/v1/tasks/${t.id}`, { token: w.tokens.deleteOnly!, headers: ifm(t.etag) });
    assert.equal(del.status, 204);
    const noDelete = await newTask(p.id);
    assert.equal((await w.call('DELETE', `/v1/tasks/${noDelete.id}`, { token: ALL.replace(/.$/, 'x'), headers: ifm(noDelete.etag) })).status, 401);
    assert.equal((await w.call('DELETE', `/v1/tasks/${noDelete.id}`, { token: RW, headers: ifm(noDelete.etag) })).status, 403, 'read+write token cannot delete');
  });

  test('a project allow-listed token cannot create projects, but may write tasks inside its project', async () => {
    const R = w.tokens.rwAllow!;
    const r = await w.call('POST', '/v1/projects', { token: R, headers: key(), body: { name: 'x' } });
    assert.equal(r.status, 403, 'rwAllow has no projects:write');
    const tok = (await mintToken(w.db.admin, w.ids.a!, { scopes: ['projects:read', 'projects:write'], projectIds: [w.ids.pA1!] })).token;
    const r2 = await w.call('POST', '/v1/projects', { token: tok, headers: key(), body: { name: 'x' } });
    assert.equal(r2.status, 403);
    assert.equal(code(r2), 'insufficient_scope');
    const inside = await w.call('POST', '/v1/tasks', { token: R, headers: key(), body: { project_id: w.ids.pA1, title: 'Allow-listed' } });
    assert.equal(inside.status, 201);
    const outside = await w.call('POST', '/v1/tasks', { token: R, headers: key(), body: { project_id: w.ids.pA2, title: 'Not allowed' } });
    assert.equal(outside.status, 404);
    assert.equal(code(outside), 'not_found');
    assert.equal(await count('tasks', `title = 'Not allowed'`), 0);
  });

  test('Idempotency-Key is required and strictly shaped on POST (400)', async () => {
    const mk = (headers: Record<string, string>) => w.call('POST', '/v1/projects', { token: RW, headers, body: { name: 'k' } });
    for (const bad of [undefined, '', 'has space', 'tab\there', 'ékezetes', 'a'.repeat(129)]) {
      const r = await mk(bad === undefined ? {} : { 'idempotency-key': bad });
      assert.equal(r.status, 400, JSON.stringify(bad));
      assert.equal(code(r), 'invalid_idempotency_key');
    }
    assert.equal((await mk({ 'idempotency-key': 'a'.repeat(128) })).status, 201);
    assert.equal((await mk({ 'idempotency-key': '!~#$%&()*+,-./:;<=>?@[]^_`{|}' })).status, 201);
  });

  test('If-Match is required (428) and must be one strong, supported tag (400); a well-formed old tag is 412', async () => {
    const p = await newProject();
    for (const m of ['PUT', 'PATCH', 'DELETE'] as const) {
      const body = m === 'PUT' ? { name: 'n', sort_order: 1 } : m === 'PATCH' ? { name: 'n' } : undefined;
      const r0 = await w.call(m, `/v1/projects/${p.id}`, { token: ALL, body });
      assert.equal(r0.status, 428, m);
      assert.equal(code(r0), 'precondition_required');
      for (const bad of ['*', 'W/"project-v1-1"', '"project-v1-1", "project-v1-2"', 'project-v1-1', '"project-v2-1"', '"project-v1-0"', '"project-v1-01"', '""']) {
        const r = await w.call(m, `/v1/projects/${p.id}`, { token: ALL, headers: ifm(bad), body });
        assert.equal(r.status, 400, `${m} ${bad}`);
        assert.equal(code(r), 'invalid_precondition');
      }
      const stale = await w.call(m, `/v1/projects/${p.id}`, { token: ALL, headers: ifm('"project-v1-99"'), body });
      assert.equal(stale.status, 412, m);
      assert.equal(code(stale), 'stale_version');
      conforms(stale.json, 'Problem');
    }
    assert.equal((await w.get(`/v1/projects/${p.id}`, { token: ALL })).json.name, p.name, 'none of the refused writes changed anything');
  });

  test('body rules: JSON content type only (415), at most 64 KiB (413), valid UTF-8 JSON (400), nothing for GET/DELETE', async () => {
    const send = (headers: Record<string, string>, body?: string) => w.call('POST', '/v1/projects', { token: RW, headers: { ...key(), ...headers }, body });
    assert.equal((await send({ 'content-type': 'text/plain' }, '{"name":"a"}')).status, 415);
    assert.equal((await send({ 'content-type': 'application/x-www-form-urlencoded' }, 'name=a')).status, 415);
    assert.equal((await send({}, '{"name":"a"}')).status, 415, 'no content type at all');
    assert.equal((await send({ 'content-type': 'application/json; charset=utf-16' }, '{"name":"a"}')).status, 415);
    assert.equal((await send({ 'content-type': 'Application/JSON; charset=UTF-8' }, '{"name":"a"}')).status, 201);
    assert.equal((await send({ 'content-type': 'application/json' }, '{"name":')).status, 400);
    assert.equal((await send({ 'content-type': 'application/json' }, '')).status, 400);
    assert.equal((await send({ 'content-type': 'application/json' }, '﻿{"name":"a"}')).status, 400, 'a BOM is not JSON');
    const huge = JSON.stringify({ name: 'x'.repeat(70 * 1024) });
    const streamed = await send({ 'content-type': 'application/json' }, huge);
    assert.equal(streamed.status, 413);
    assert.equal(code(streamed), 'payload_too_large');
    const declared = await send({ 'content-type': 'application/json', 'content-length': '70000' }, '{"name":"a"}');
    assert.equal(declared.status, 413, 'a declared size over the cap is refused before reading');
    const p = await newProject();
    const delBody = await w.call('DELETE', `/v1/projects/${p.id}`, { token: ALL, headers: { ...ifm('"project-v1-1"'), 'content-length': '2' }, body: '{}' });
    assert.equal(delBody.status, 400, 'DELETE takes no body');
    assert.equal((await w.call('DELETE', `/v1/projects/${p.id}?force=1`, { token: ALL, headers: ifm('"project-v1-1"') })).status, 400, 'nor any query');
  });
});

describe('POST /v1/projects', () => {
  test('creates a project: 201, Location, ETag, contract shape, readable afterwards, server-owned fields', async () => {
    const r = await w.call('POST', '/v1/projects', { token: RW, headers: key(), body: { name: '  Új projekt  ', sort_order: 42 } });
    assert.equal(r.status, 201);
    conforms(r.json, 'Project');
    assert.equal(r.json.name, 'Új projekt', 'trimmed');
    assert.equal(r.json.sort_order, 42);
    assert.equal(r.json.version, '1');
    assert.equal(r.headers.get('location'), `/v1/projects/${r.json.id}`);
    assert.equal(r.headers.get('etag'), '"project-v1-1"');
    assert.equal(r.headers.get('idempotency-replayed'), null);
    assert.equal(r.headers.get('cache-control'), 'no-store');
    assert.equal(r.headers.get('content-type'), 'application/json');
    const g = await w.get(r.headers.get('location')!, { token: RW });
    assert.deepEqual(g.json, r.json, 'GET returns exactly what POST returned');
    const owner = (await w.db.admin.query('select owner_id, version from public.projects where id = $1', [r.json.id])).rows[0];
    assert.equal(owner.owner_id, w.ids.a);
  });

  test('without sort_order the project goes to the end of the live projects', async () => {
    const max = Number((await w.db.admin.query('select max(sort_order) m from public.projects where owner_id = $1 and deleted_at is null', [w.ids.a])).rows[0].m);
    const p = await newProject();
    assert.equal(p.sort_order, Math.floor(max) + 1);
  });

  test('field errors are 422 with a per-field list, and nothing is saved', async () => {
    const before = await count('projects');
    const post = (body: unknown) => w.call('POST', '/v1/projects', { token: RW, headers: key(), body });
    const cases: Array<[unknown, string[]]> = [
      [{}, ['name:required']],
      [{ name: 5 }, ['name:invalid_type']],
      [{ name: '   ' }, ['name:too_short']],
      [{ name: 'x'.repeat(201) }, ['name:too_long']],
      [{ name: '😀'.repeat(101) }, ['name:too_long']],   // 202 UTF-16 code units
      [{ name: null }, ['name:null_not_allowed']],
      [{ name: 'a', sort_order: -1 }, ['sort_order:invalid_value']],
      [{ name: 'a', sort_order: 1.5 }, ['sort_order:invalid_value']],
      [{ name: 'a', sort_order: 2147483648 }, ['sort_order:invalid_value']],
      [{ name: 'a', sort_order: '1' }, ['sort_order:invalid_value']],
      [{ name: 'a', color: 'red' }, ['color:unknown_field']],
      [{ name: 'a', id: randomUUID() }, ['id:read_only']],
      [{ name: 'a', version: '3', created_at: 'x', owner_id: w.ids.b }, ['created_at:read_only', 'owner_id:read_only', 'version:read_only']],
      [[], ['$:invalid_type']],
      [null, ['$:invalid_type']],
      [{ name: 5, extra: 1 }, ['extra:unknown_field', 'name:invalid_type']],
    ];
    for (const [body, expected] of cases) {
      const r = await post(body);
      assert.equal(r.status, 422, JSON.stringify(body));
      assert.equal(code(r), 'validation_failed');
      conforms(r.json, 'Problem');
      assert.deepEqual(fields(r), expected, JSON.stringify(body));
    }
    assert.equal((await post({ name: '😀'.repeat(100) })).status, 201, '200 UTF-16 units are allowed');
    assert.equal(await count('projects'), before + 1);
  });
});

describe('POST /v1/tasks', () => {
  test('creates a task with defaults; Location, ETag, contract shape; readable afterwards', async () => {
    const p = await newProject();
    const r = await w.call('POST', '/v1/tasks', { token: RW, headers: key(), body: { project_id: p.id, title: '  Első  ' } });
    assert.equal(r.status, 201);
    conforms(r.json, 'Task');
    assert.deepEqual(
      { ...r.json, id: 'x', created_at: 'x', updated_at: 'x' },
      { id: 'x', version: '1', created_at: 'x', updated_at: 'x', project_id: p.id, parent_id: null, title: 'Első', status: 'open', priority: 'none', due_date: null, due_time: null, sort_order: 0, completed_at: null, notes: '' });
    assert.equal(r.headers.get('location'), `/v1/tasks/${r.json.id}`);
    assert.equal(r.headers.get('etag'), '"task-v1-1"');
    assert.deepEqual((await w.get(`/v1/tasks/${r.json.id}`, { token: RW })).json, r.json);
  });

  test('all fields, sibling-aware default sort_order, subtasks, done-on-create sets completed_at', async () => {
    const p = await newProject();
    const a = await newTask(p.id, { title: 'A', sort_order: 5, priority: 'high', due_date: '2027-03-01', due_time: '08:30', notes: 'jegyzet', status: 'in_progress' });
    conforms(a, 'Task');
    assert.equal(a.sort_order, 5);
    assert.equal(a.due_time, '08:30');
    const b = await newTask(p.id, { title: 'B' });
    assert.equal(b.sort_order, 6, 'next place among the root tasks');
    const child = await newTask(p.id, { title: 'child', parent_id: a.id });
    assert.equal(child.parent_id, a.id);
    assert.equal(child.sort_order, 0, 'siblings are counted per parent');
    const done = await newTask(p.id, { title: 'Done', status: 'done' });
    assert.match(done.completed_at, /Z$/);
  });

  test('field errors are 422; a reference to an unusable parent is one uniform error', async () => {
    const p = await newProject();
    const other = await newProject('Másik');
    const root = await newTask(p.id, { title: 'root' });
    const foreignParent = (await w.call('GET', `/v1/tasks/${w.ids.tB1}`, { token: w.tokens.allB! })).json.id as string;
    const before = await count('tasks');
    const post = (body: Record<string, unknown>) => w.call('POST', '/v1/tasks', { token: RW, headers: key(), body: { project_id: p.id, title: 't', ...body } });
    const cases: Array<[Record<string, unknown>, string[]]> = [
      [{ title: '' }, ['title:too_short']],
      [{ title: 'x'.repeat(201) }, ['title:too_long']],
      [{ notes: 'x'.repeat(16001) }, ['notes:too_long']],
      [{ notes: 7 }, ['notes:invalid_type']],
      [{ status: 'finished' }, ['status:invalid_value']],
      [{ priority: 'urgent' }, ['priority:invalid_value']],
      [{ due_date: '2027-02-30' }, ['due_date:invalid_value']],
      [{ due_date: '2027-2-3' }, ['due_date:invalid_value']],
      [{ due_time: '24:00', due_date: '2027-01-01' }, ['due_time:invalid_value']],
      [{ due_time: '9:00', due_date: '2027-01-01' }, ['due_time:invalid_value']],
      [{ due_time: '09:00' }, ['due_time:requires_due_date']],
      [{ due_time: '09:00', due_date: null }, ['due_time:requires_due_date']],
      [{ parent_id: 'not-a-uuid' }, ['parent_id:invalid_value']],
      [{ parent_id: randomUUID() }, ['parent_id:invalid_reference']],
      [{ parent_id: foreignParent }, ['parent_id:invalid_reference']],
      [{ parent_id: root.id, project_id: other.id }, ['parent_id:invalid_reference']],
      [{ title: null }, ['title:null_not_allowed']],
      [{ sort_order: 2147483648 }, ['sort_order:invalid_value']],
      [{ completed_at: '2027-01-01T00:00:00Z' }, ['completed_at:read_only']],
      [{ colour: 'x' }, ['colour:unknown_field']],
    ];
    for (const [body, expected] of cases) {
      const r = await post(body);
      assert.equal(r.status, 422, JSON.stringify(body));
      assert.deepEqual(fields(r), expected, JSON.stringify(body));
    }
    assert.equal((await post({ project_id: undefined as unknown as string })).status, 422);
    assert.equal(await count('tasks'), before, 'no invalid request saved anything');
  });

  test('a project that is missing, deleted or another account\'s is 404 without a hint which', async () => {
    const mine = await newProject();
    await w.call('POST', '/v1/tasks', { token: RW, headers: key(), body: { project_id: mine.id, title: 'x' } });
    const bodies = [{ project_id: randomUUID() }, { project_id: w.ids.pB1 }, { project_id: w.ids.pA4 }];
    for (const b of bodies) {
      const r = await w.call('POST', '/v1/tasks', { token: RW, headers: key(), body: { title: 't', ...b } });
      assert.equal(r.status, 404, JSON.stringify(b));
      assert.equal(code(r), 'not_found');
    }
    assert.equal(await count('tasks', `owner_id = $1 and project_id = $2`, [w.ids.b, w.ids.pB1]), 1, 'B\'s data is untouched');
  });

  test('an archived parent takes no new child, a deleted parent neither', async () => {
    const p = await newProject();
    const arch = await newTask(p.id, { status: 'archived' });
    const gone = await newTask(p.id, { title: 'gone' });
    assert.equal((await w.call('DELETE', `/v1/tasks/${gone.id}`, { token: ALL, headers: ifm(gone.etag) })).status, 204);
    for (const parent of [arch.id, gone.id]) {
      const r = await w.call('POST', '/v1/tasks', { token: RW, headers: key(), body: { project_id: p.id, title: 'child', parent_id: parent } });
      assert.equal(r.status, 422);
      assert.deepEqual(fields(r), ['parent_id:invalid_reference']);
    }
  });
});

describe('idempotent POST', () => {
  test('the same key and the same request replay the original answer: same id, Idempotency-Replayed, no second row', async () => {
    const p = await newProject();
    const k = { 'idempotency-key': randomUUID() };
    const body = { project_id: p.id, title: 'Egyszer' };
    const first = await w.call('POST', '/v1/tasks', { token: RW, headers: k, body });
    const second = await w.call('POST', '/v1/tasks', { token: RW, headers: k, body });
    assert.equal(first.status, 201);
    assert.equal(second.status, 201);
    assert.equal(first.headers.get('idempotency-replayed'), null);
    assert.equal(second.headers.get('idempotency-replayed'), 'true');
    assert.deepEqual(second.json, first.json);
    assert.equal(second.headers.get('location'), first.headers.get('location'));
    assert.equal(second.headers.get('etag'), first.headers.get('etag'));
    assert.equal(await count('tasks', `project_id = $1`, [p.id]), 1);
  });

  test('the request is compared after normalisation: omitted defaults equal explicit defaults, key order is irrelevant', async () => {
    const p = await newProject();
    const k = { 'idempotency-key': randomUUID() };
    const first = await w.call('POST', '/v1/tasks', { token: RW, headers: k, body: { project_id: p.id, title: ' Ugyanaz ' } });
    const again = await w.call('POST', '/v1/tasks', { token: RW, headers: k, body: { notes: '', priority: 'none', title: 'Ugyanaz', status: 'open', project_id: p.id, parent_id: null } });
    assert.equal(again.status, 201);
    assert.equal(again.headers.get('idempotency-replayed'), 'true');
    assert.equal(again.json.id, first.json.id);
  });

  test('the same key with different content is 409 idempotency_conflict and creates nothing', async () => {
    const p = await newProject();
    const k = { 'idempotency-key': randomUUID() };
    await w.call('POST', '/v1/tasks', { token: RW, headers: k, body: { project_id: p.id, title: 'A' } });
    for (const body of [{ project_id: p.id, title: 'B' }, { project_id: p.id, title: 'A', priority: 'low' }]) {
      const r = await w.call('POST', '/v1/tasks', { token: RW, headers: k, body });
      assert.equal(r.status, 409);
      assert.equal(code(r), 'idempotency_conflict');
    }
    assert.equal(await count('tasks', `project_id = $1`, [p.id]), 1);
    const pr = { 'idempotency-key': randomUUID() };
    await w.call('POST', '/v1/projects', { token: RW, headers: pr, body: { name: 'P1' } });
    assert.equal((await w.call('POST', '/v1/projects', { token: RW, headers: pr, body: { name: 'P2' } })).status, 409);
    // the key space of tasks and projects is separate
    assert.equal((await w.call('POST', '/v1/tasks', { token: RW, headers: pr, body: { project_id: p.id, title: 'other route' } })).status, 201);
  });

  test('a key is scoped to the account and to the integration (client), not to the token', async () => {
    const p = await newProject();
    const k = { 'idempotency-key': randomUUID() };
    const body = { project_id: p.id, title: 'Kliens' };
    const scopes = ['projects:read', 'tasks:read', 'tasks:write'];
    const base = await mintToken(w.db.admin, w.ids.a!, { scopes });
    const first = await w.call('POST', '/v1/tasks', { token: base.token, headers: k, body });
    // another token of the SAME integration (rotation keeps the client id): replays
    const rotated = await mintToken(w.db.admin, w.ids.a!, { scopes, clientId: base.clientId });
    const replay = await w.call('POST', '/v1/tasks', { token: rotated.token, headers: k, body });
    assert.equal(replay.headers.get('idempotency-replayed'), 'true', 'a rotated token of the same integration replays');
    assert.equal(replay.json.id, first.json.id);
    // a different integration of the same account: independent
    const other = await w.call('POST', '/v1/tasks', { token: (await mintToken(w.db.admin, w.ids.a!, { scopes })).token, headers: k, body });
    assert.equal(other.status, 201);
    assert.equal(other.headers.get('idempotency-replayed'), null);
    assert.notEqual(other.json.id, first.json.id);
    // a different account: independent, and sees nothing of A
    const b = await w.call('POST', '/v1/projects', { token: w.tokens.allB!, headers: k, body: { name: 'B-kulcs' } });
    assert.equal(b.status, 201);
  });

  test('project keys are scoped per integration too: another integration with the same key creates its own project', async () => {
    const scopes = ['projects:read', 'projects:write'];
    const k = { 'idempotency-key': randomUUID() };
    const one = await mintToken(w.db.admin, w.ids.a!, { scopes });
    const first = await w.call('POST', '/v1/projects', { token: one.token, headers: k, body: { name: 'Integrációs kulcs' } });
    const rotated = await mintToken(w.db.admin, w.ids.a!, { scopes, clientId: one.clientId });
    const replay = await w.call('POST', '/v1/projects', { token: rotated.token, headers: k, body: { name: 'Integrációs kulcs' } });
    assert.equal(replay.headers.get('idempotency-replayed'), 'true');
    assert.equal(replay.json.id, first.json.id);
    const other = await w.call('POST', '/v1/projects', { token: (await mintToken(w.db.admin, w.ids.a!, { scopes })).token, headers: k, body: { name: 'Integrációs kulcs' } });
    assert.equal(other.status, 201);
    assert.equal(other.headers.get('idempotency-replayed'), null);
    assert.notEqual(other.json.id, first.json.id);
  });

  test('revoked access gets no replay; a resource deleted since gets 404 and no duplicate', async () => {
    const p = await newProject();
    const tok = await mintToken(w.db.admin, w.ids.a!, { scopes: ['projects:read', 'tasks:read', 'tasks:write', 'tasks:delete'] });
    const k = { 'idempotency-key': randomUUID() };
    const body = { project_id: p.id, title: 'Törlendő' };
    const first = await w.call('POST', '/v1/tasks', { token: tok.token, headers: k, body });
    assert.equal(first.status, 201);
    assert.equal((await w.call('DELETE', `/v1/tasks/${first.json.id}`, { token: tok.token, headers: ifm(first.headers.get('etag')!) })).status, 204);
    const after = await w.call('POST', '/v1/tasks', { token: tok.token, headers: k, body });
    assert.equal(after.status, 404, 'the original was deleted: no resurrection, no duplicate');
    assert.equal(await count('tasks', `project_id = $1 and deleted_at is null`, [p.id]), 0);
    assert.equal(await count('tasks', `project_id = $1`, [p.id]), 1);
    await w.db.admin.query('update nexora_rest.tokens set revoked_at = now() where id = $1', [tok.tokenId]);
    const revoked = await w.call('POST', '/v1/tasks', { token: tok.token, headers: k, body });
    assert.equal(revoked.status, 401);
    assert.equal(revoked.headers.get('idempotency-replayed'), null);
  });

  test('a replay is checked against the caller\'s CURRENT allow-list', async () => {
    const p = await newProject();
    const wide = await mintToken(w.db.admin, w.ids.a!, { scopes: ['projects:read', 'tasks:read', 'tasks:write'] });
    const k = { 'idempotency-key': randomUUID() };
    const body = { project_id: p.id, title: 'Szűkülő' };
    assert.equal((await w.call('POST', '/v1/tasks', { token: wide.token, headers: k, body })).status, 201);
    const narrow = await mintToken(w.db.admin, w.ids.a!, { scopes: ['projects:read', 'tasks:read', 'tasks:write'], projectIds: [w.ids.pA1!], clientId: wide.clientId });
    const r = await w.call('POST', '/v1/tasks', { token: narrow.token, headers: k, body });
    assert.equal(r.status, 404);
  });

  test('five identical requests racing each other create exactly one resource', async () => {
    const p = await newProject();
    const k = { 'idempotency-key': randomUUID() };
    const body = { project_id: p.id, title: 'Verseny' };
    const rs = await Promise.all(Array.from({ length: 5 }, () => w.call('POST', '/v1/tasks', { token: RW, headers: k, body })));
    assert.deepEqual(rs.map((r) => r.status), [201, 201, 201, 201, 201]);
    assert.equal(new Set(rs.map((r) => r.json.id)).size, 1);
    assert.equal(rs.filter((r) => r.headers.get('idempotency-replayed') === 'true').length, 4);
    assert.equal(await count('tasks', `project_id = $1`, [p.id]), 1);
  });

  test('five racing requests with one key but different content: one wins, the others are conflicts', async () => {
    const p = await newProject();
    const k = { 'idempotency-key': randomUUID() };
    const rs = await Promise.all(Array.from({ length: 5 }, (_, i) => w.call('POST', '/v1/tasks', { token: RW, headers: k, body: { project_id: p.id, title: `V${i}` } })));
    assert.equal(rs.filter((r) => r.status === 201).length, 1);
    assert.equal(rs.filter((r) => r.status === 409).length, 4);
    assert.equal(await count('tasks', `project_id = $1`, [p.id]), 1);
  });
});

describe('PATCH /v1/tasks/{id}', () => {
  test('applies the given fields, keeps the others, returns the full object with the next ETag', async () => {
    const p = await newProject();
    const t = await newTask(p.id, { title: 'Régi', priority: 'low', notes: 'marad', due_date: '2027-05-05', due_time: '10:00' });
    const r = await w.call('PATCH', `/v1/tasks/${t.id}`, { token: RW, headers: ifm(t.etag), body: { title: '  Új  ', priority: 'high' } });
    assert.equal(r.status, 200);
    conforms(r.json, 'Task');
    assert.equal(r.json.title, 'Új');
    assert.equal(r.json.priority, 'high');
    assert.equal(r.json.notes, 'marad');
    assert.equal(r.json.due_time, '10:00');
    assert.equal(r.json.version, '2');
    assert.equal(r.headers.get('etag'), '"task-v1-2"');
    assert.deepEqual((await w.get(`/v1/tasks/${t.id}`, { token: RW })).json, r.json);
  });

  test('a stale tag is 412 even for a field nobody else touched; the stale write changes nothing', async () => {
    const p = await newProject();
    const t = await newTask(p.id);
    assert.equal((await w.call('PATCH', `/v1/tasks/${t.id}`, { token: RW, headers: ifm(t.etag), body: { notes: 'első' } })).status, 200);
    const stale = await w.call('PATCH', `/v1/tasks/${t.id}`, { token: RW, headers: ifm(t.etag), body: { priority: 'high' } });
    assert.equal(stale.status, 412);
    assert.equal(code(stale), 'stale_version');
    const now = (await w.get(`/v1/tasks/${t.id}`, { token: RW })).json;
    assert.equal(now.priority, 'none');
    assert.equal(now.notes, 'első');
    assert.equal(await count('tasks', `1 = (select 1) and id = $1 and version = 2`, [t.id]), 1);
    assert.equal(Number((await w.db.admin.query('select count(*) from public.sync_conflicts where user_id = $1', [w.ids.a])).rows[0].count), 0, 'no desktop conflict record is created');
  });

  test('an unchanged request does not bump the version', async () => {
    const p = await newProject();
    const t = await newTask(p.id, { title: 'Ugyanaz', priority: 'low' });
    const r = await w.call('PATCH', `/v1/tasks/${t.id}`, { token: RW, headers: ifm(t.etag), body: { title: ' Ugyanaz ', priority: 'low' } });
    assert.equal(r.status, 200);
    assert.equal(r.json.version, '1');
    assert.equal(r.headers.get('etag'), t.etag);
    assert.equal(r.json.updated_at, t.updated_at);
  });

  test('validation: empty patch, null on a non-nullable field, read-only and unknown fields; one bad field saves nothing', async () => {
    const p = await newProject();
    const t = await newTask(p.id, { title: 'Marad' });
    const patch = (body: unknown) => w.call('PATCH', `/v1/tasks/${t.id}`, { token: RW, headers: ifm(t.etag), body });
    const cases: Array<[unknown, string[]]> = [
      [{}, ['$:empty_patch']],
      [{ title: null }, ['title:null_not_allowed']],
      [{ status: null }, ['status:null_not_allowed']],
      [{ project_id: w.ids.pA1 }, ['project_id:read_only']],
      [{ id: randomUUID() }, ['id:read_only']],
      [{ completed_at: null }, ['completed_at:read_only']],
      [{ version: '9' }, ['version:read_only']],
      [{ nope: 1 }, ['nope:unknown_field']],
      [{ title: 'Jó', priority: 'extreme' }, ['priority:invalid_value']],
      [{ due_date: null, due_time: '09:00' }, ['due_time:requires_due_date']],
      [{ due_time: '09:00' }, ['due_time:requires_due_date']],   // the stored task has no date
      [{ parent_id: t.id }, ['parent_id:invalid_reference']],
    ];
    for (const [body, expected] of cases) {
      const r = await patch(body);
      assert.equal(r.status, 422, JSON.stringify(body));
      assert.deepEqual(fields(r), expected, JSON.stringify(body));
    }
    const now = (await w.get(`/v1/tasks/${t.id}`, { token: RW })).json;
    assert.equal(now.version, '1');
    assert.equal(now.title, 'Marad');
  });

  test('due date and time: null time keeps the date; null date clears the time; a new date keeps the time; a time needs a date', async () => {
    const p = await newProject();
    const t = await newTask(p.id, { due_date: '2027-06-01', due_time: '09:00' });
    const step = async (body: unknown, tag: string) => {
      const r = await w.call('PATCH', `/v1/tasks/${t.id}`, { token: RW, headers: ifm(tag), body });
      assert.equal(r.status, 200, JSON.stringify(body) + r.text);
      return r;
    };
    let r = await step({ due_date: '2027-06-15' }, '"task-v1-1"');
    assert.deepEqual([r.json.due_date, r.json.due_time], ['2027-06-15', '09:00']);
    r = await step({ due_time: null }, '"task-v1-2"');
    assert.deepEqual([r.json.due_date, r.json.due_time], ['2027-06-15', null]);
    r = await step({ due_time: '17:45' }, '"task-v1-3"');
    assert.deepEqual([r.json.due_date, r.json.due_time], ['2027-06-15', '17:45']);
    r = await step({ due_date: null }, '"task-v1-4"');
    assert.deepEqual([r.json.due_date, r.json.due_time], [null, null]);
    const bad = await w.call('PATCH', `/v1/tasks/${t.id}`, { token: RW, headers: ifm('"task-v1-5"'), body: { due_time: '10:00' } });
    assert.equal(bad.status, 422);
    r = await step({ due_date: '2027-07-01', due_time: '10:00' }, '"task-v1-5"');
    assert.deepEqual([r.json.due_date, r.json.due_time], ['2027-07-01', '10:00']);
  });

  test('completed_at is the server\'s: set on done, kept while done, cleared when the task leaves done', async () => {
    const p = await newProject();
    const t = await newTask(p.id);
    const patch = (body: unknown, v: number) => w.call('PATCH', `/v1/tasks/${t.id}`, { token: RW, headers: ifm(`"task-v1-${v}"`), body });
    const done = await patch({ status: 'done' }, 1);
    assert.match(done.json.completed_at, /Z$/);
    const kept = await patch({ status: 'done', title: 'Átírva' }, 2);
    assert.equal(kept.json.completed_at, done.json.completed_at);
    const reopened = await patch({ status: 'in_progress' }, 3);
    assert.equal(reopened.json.completed_at, null);
    const archived = await patch({ status: 'archived' }, 4);
    assert.equal(archived.json.completed_at, null);
  });

  test('moving a task: valid parent, root, never itself or its own descendant, never across projects; sort_order is kept', async () => {
    const p = await newProject();
    const a = await newTask(p.id, { title: 'A' });
    const b = await newTask(p.id, { title: 'B' });
    const c = await newTask(p.id, { title: 'C', parent_id: b.id });
    const patch = (id: string, v: string, body: unknown) => w.call('PATCH', `/v1/tasks/${id}`, { token: RW, headers: ifm(`"task-v1-${v}"`), body });
    const moved = await patch(a.id, '1', { parent_id: b.id });
    assert.equal(moved.status, 200);
    assert.equal(moved.json.parent_id, b.id);
    assert.equal(moved.json.sort_order, a.sort_order);
    assert.deepEqual(fields(await patch(b.id, '1', { parent_id: b.id })), ['parent_id:invalid_reference'], 'itself');
    assert.deepEqual(fields(await patch(b.id, '1', { parent_id: c.id })), ['parent_id:invalid_reference'], 'its child: a cycle');
    assert.deepEqual(fields(await patch(b.id, '1', { parent_id: a.id })), ['parent_id:invalid_reference'], 'its descendant');
    const q = await newProject('Más projekt');
    const foreign = await newTask(q.id);
    assert.deepEqual(fields(await patch(b.id, '1', { parent_id: foreign.id })), ['parent_id:invalid_reference'], 'across projects');
    const root = await patch(a.id, '2', { parent_id: null });
    assert.equal(root.json.parent_id, null);
  });

  test('404 for a task that does not exist, was deleted, is another account\'s or outside the token\'s allow-list', async () => {
    const p = await newProject();
    const t = await newTask(p.id);
    const patch = (id: string, token: string) => w.call('PATCH', `/v1/tasks/${id}`, { token, headers: ifm(t.etag), body: { title: 'x' } });
    for (const [id, token] of [[randomUUID(), RW], [w.ids.tB1!, RW], [t.id, w.tokens.allB!], [t.id, w.tokens.rwAllow!], [w.ids.t5!, RW]] as const) {
      const r = await patch(id, token);
      assert.equal(r.status, 404, `${id}`);
      assert.equal(code(r), 'not_found');
    }
    assert.equal((await w.get(`/v1/tasks/${w.ids.tB1}`, { token: w.tokens.allB! })).json.title, 'B-SECRET feladat');
    assert.equal((await w.call('PATCH', '/v1/tasks/not-a-uuid', { token: RW, headers: ifm(t.etag), body: { title: 'x' } })).status, 400);
  });

  test('two writers with the same tag: exactly one wins, the other gets 412', async () => {
    const p = await newProject();
    const t = await newTask(p.id);
    const rs = await Promise.all(['a', 'b', 'c', 'd'].map((n) => w.call('PATCH', `/v1/tasks/${t.id}`, { token: RW, headers: ifm(t.etag), body: { title: `Író ${n}` } })));
    assert.equal(rs.filter((r) => r.status === 200).length, 1);
    assert.equal(rs.filter((r) => r.status === 412).length, 3);
    assert.equal((await w.get(`/v1/tasks/${t.id}`, { token: RW })).json.version, '2');
  });

  /** Inserts a desktop sync conflict (synthetic rows, local database only) for one entity. */
  async function openConflict(type: 'task' | 'project', id: string) {
    const dev = randomUUID();
    const op = randomUUID();
    const c = await w.db.admin.connect();
    try {
      await c.query('insert into public.devices (id, user_id, label) values ($1, $2, $3)', [dev, w.ids.a, 'desktop']);
      await c.query(`insert into public.sync_operations (user_id, operation_id, device_id, entity_type, entity_id, op_type, base_version, patch, request_hash, status, result, server_seq)
                     values ($1, $2, $3, $4, $5, 'update', 1, '{}', 'h', 'conflict', '{}', nextval('nexora_private.change_seq'))`, [w.ids.a, op, dev, type, id]);
      await c.query(`insert into public.sync_conflicts (user_id, operation_id, kind, entity_type, entity_id, fields, base_version, server_version, server_value, client_value, status)
                     values ($1, $2, 'field', $3, $4, array['title'], 1, 1, '{}', '{}', 'open')`, [w.ids.a, op, type, id]);
    } finally { c.release(); }
  }
  const conflictRows = async () => Number((await w.db.admin.query('select count(*) from public.sync_conflicts where user_id = $1', [w.ids.a])).rows[0].count);

  test('an open desktop sync conflict on the task blocks the write (409 blocked_by_conflict) and the API adds no conflict', async () => {
    const p = await newProject();
    const t = await newTask(p.id);
    await openConflict('task', t.id);
    const before = await conflictRows();
    const r = await w.call('PATCH', `/v1/tasks/${t.id}`, { token: RW, headers: ifm(t.etag), body: { title: 'blokkolt' } });
    assert.equal(r.status, 409);
    assert.equal(code(r), 'blocked_by_conflict');
    assert.equal((await w.get(`/v1/tasks/${t.id}`, { token: RW })).json.title, 'Teszt feladat', 'the blocked write changed nothing');
    assert.equal((await w.call('DELETE', `/v1/tasks/${t.id}`, { token: ALL, headers: ifm(t.etag) })).status, 409, 'DELETE is blocked by the same conflict');
    assert.equal(await conflictRows(), before, 'a blocked write creates no further conflict');
  });

  test('the block is strictly per resource: a conflict on one task or on the parent project does not block its siblings, other tasks, or the project', async () => {
    const p = await newProject();
    const t1 = await newTask(p.id);
    const t2 = await newTask(p.id);
    await openConflict('task', t1.id);
    const sibling = await w.call('PATCH', `/v1/tasks/${t2.id}`, { token: RW, headers: ifm(t2.etag), body: { title: 'testvér szabad' } });
    assert.equal(sibling.status, 200, 'a sibling task is writable');
    const project = await w.call('PATCH', `/v1/projects/${p.id}`, { token: RW, headers: ifm('"project-v1-1"'), body: { name: 'szülő szabad' } });
    assert.equal(project.status, 200, 'the parent project of a conflicted task is writable');
    const create = await w.call('POST', '/v1/tasks', { token: RW, headers: { 'idempotency-key': randomUUID() }, body: { project_id: p.id, title: 'új a konfliktusos mellett' } });
    assert.equal(create.status, 201, 'creating a task next to a conflicted one is allowed');
    const p2 = await newProject();
    await openConflict('project', p2.id);
    const inner = await newTask(p2.id);
    const inside = await w.call('PATCH', `/v1/tasks/${inner.id}`, { token: RW, headers: ifm(inner.etag), body: { title: 'a projekt konfliktusa nem blokkolja a feladatait' } });
    assert.equal(inside.status, 200, 'a conflict on a project does not block the tasks inside it');
    const blocked = await w.call('PATCH', `/v1/projects/${p2.id}`, { token: RW, headers: ifm('"project-v1-1"'), body: { name: 'blokkolt projekt' } });
    assert.equal(blocked.status, 409);
    assert.equal(code(blocked), 'blocked_by_conflict');
  });

  test('a resolved conflict no longer blocks', async () => {
    const p = await newProject();
    const t = await newTask(p.id);
    await openConflict('task', t.id);
    await w.db.admin.query("update public.sync_conflicts set status = 'resolved_server', resolved_at = now(), resolution_source = 'user' where user_id = $1 and entity_id = $2", [w.ids.a, t.id]);
    assert.equal((await w.call('PATCH', `/v1/tasks/${t.id}`, { token: RW, headers: ifm(t.etag), body: { title: 'feloldva' } })).status, 200);
  });
});

describe('PUT', () => {
  test('PUT /v1/tasks/{id} replaces every writable field: all are required, nullable ones take explicit null, 200 without an ETag header', async () => {
    const p = await newProject();
    const t = await newTask(p.id, { title: 'Régi', notes: 'régi jegyzet', priority: 'high', due_date: '2027-08-08', due_time: '12:00' });
    const full = { parent_id: null, title: 'Teljes csere', notes: '', status: 'review', priority: 'low', due_date: null, due_time: null, sort_order: 9 };
    const r = await w.call('PUT', `/v1/tasks/${t.id}`, { token: RW, headers: ifm(t.etag), body: full });
    assert.equal(r.status, 200);
    conforms(r.json, 'Task');
    assert.deepEqual({ ...r.json, id: 'x', created_at: 'x', updated_at: 'x', project_id: 'x', version: 'x' },
      { id: 'x', created_at: 'x', updated_at: 'x', project_id: 'x', version: 'x', completed_at: null, ...full });
    assert.equal(r.headers.get('etag'), null, 'the contract lists no ETag for PUT');
    assert.equal(r.headers.get('cache-control'), 'no-store');
    const g = await w.get(`/v1/tasks/${t.id}`, { token: RW });
    assert.deepEqual(g.json, r.json);
    assert.equal(g.headers.get('etag'), '"task-v1-2"');
    for (const missing of Object.keys(full)) {
      const { [missing]: _drop, ...rest } = full as Record<string, unknown>;
      const m = await w.call('PUT', `/v1/tasks/${t.id}`, { token: RW, headers: ifm('"task-v1-2"'), body: rest });
      assert.equal(m.status, 422, missing);
      assert.deepEqual(fields(m), [`${missing}:required`]);
    }
    const withProject = await w.call('PUT', `/v1/tasks/${t.id}`, { token: RW, headers: ifm('"task-v1-2"'), body: { ...full, project_id: w.ids.pA2 } });
    assert.deepEqual(fields(withProject), ['project_id:read_only']);
    const noop = await w.call('PUT', `/v1/tasks/${t.id}`, { token: RW, headers: ifm('"task-v1-2"'), body: full });
    assert.equal(noop.status, 200);
    assert.equal(noop.json.version, '2', 'a replace that changes nothing does not bump the version');
  });

  test('PUT /v1/projects/{id}: name and sort_order are required; creates nothing for an unknown id (no upsert)', async () => {
    const p = await newProject();
    const ok = await w.call('PUT', `/v1/projects/${p.id}`, { token: RW, headers: ifm('"project-v1-1"'), body: { name: 'Átnevezve', sort_order: 77 } });
    assert.equal(ok.status, 200);
    conforms(ok.json, 'Project');
    assert.equal(ok.json.name, 'Átnevezve');
    assert.equal(ok.json.sort_order, 77);
    assert.equal(ok.headers.get('etag'), null);
    assert.deepEqual(fields(await w.call('PUT', `/v1/projects/${p.id}`, { token: RW, headers: ifm('"project-v1-2"'), body: { name: 'csak név' } })), ['sort_order:required']);
    const fresh = randomUUID();
    const up = await w.call('PUT', `/v1/projects/${fresh}`, { token: RW, headers: ifm('"project-v1-1"'), body: { name: 'Upsert', sort_order: 0 } });
    assert.equal(up.status, 404);
    assert.equal(await count('projects', 'id = $1', [fresh]), 0);
  });
});

describe('PATCH /v1/projects/{id}', () => {
  test('renames and reorders; the new ETag; others\' projects and tombstones are 404', async () => {
    const p = await newProject();
    const r = await w.call('PATCH', `/v1/projects/${p.id}`, { token: RW, headers: ifm('"project-v1-1"'), body: { name: 'Átnevezett' } });
    assert.equal(r.status, 200);
    conforms(r.json, 'Project');
    assert.equal(r.headers.get('etag'), '"project-v1-2"');
    assert.equal(r.json.sort_order, p.sort_order);
    for (const id of [w.ids.pB1!, w.ids.pA4!, randomUUID()]) {
      assert.equal((await w.call('PATCH', `/v1/projects/${id}`, { token: RW, headers: ifm('"project-v1-1"'), body: { name: 'x' } })).status, 404, id);
    }
    assert.equal((await w.call('PATCH', `/v1/projects/${w.ids.pA2}`, { token: w.tokens.rwAllow!, headers: ifm('"project-v1-1"'), body: { name: 'x' } })).status, 403, 'rwAllow has no projects:write');
  });
});

describe('DELETE', () => {
  test('a task: 204 with no body, then 404 everywhere; the tombstone stays and is never revived', async () => {
    const p = await newProject();
    const t = await newTask(p.id);
    const r = await w.call('DELETE', `/v1/tasks/${t.id}`, { token: ALL, headers: ifm(t.etag) });
    assert.equal(r.status, 204);
    assert.equal(r.text, '');
    assert.equal(r.headers.get('content-type'), null);
    assert.equal((await w.get(`/v1/tasks/${t.id}`, { token: ALL })).status, 404);
    assert.equal((await w.call('DELETE', `/v1/tasks/${t.id}`, { token: ALL, headers: ifm(t.etag) })).status, 404);
    assert.equal((await w.call('PATCH', `/v1/tasks/${t.id}`, { token: ALL, headers: ifm('"task-v1-2"'), body: { title: 'revive' } })).status, 404);
    assert.equal(await count('tasks', 'id = $1 and deleted_at is not null', [t.id]), 1);
    const list = await w.get(`/v1/tasks?project_id=${p.id}`, { token: ALL });
    assert.deepEqual(list.json.data, []);
  });

  test('a stale tag is 412 and deletes nothing', async () => {
    const p = await newProject();
    const t = await newTask(p.id);
    await w.call('PATCH', `/v1/tasks/${t.id}`, { token: ALL, headers: ifm(t.etag), body: { title: 'változott' } });
    const r = await w.call('DELETE', `/v1/tasks/${t.id}`, { token: ALL, headers: ifm(t.etag) });
    assert.equal(r.status, 412);
    assert.equal((await w.get(`/v1/tasks/${t.id}`, { token: ALL })).status, 200);
  });

  test('a task with live subtasks is 409 resource_not_empty; once they are gone it can be deleted', async () => {
    const p = await newProject();
    const parent = await newTask(p.id, { title: 'szülő' });
    const child = await newTask(p.id, { title: 'gyerek', parent_id: parent.id });
    const r = await w.call('DELETE', `/v1/tasks/${parent.id}`, { token: ALL, headers: ifm(parent.etag) });
    assert.equal(r.status, 409);
    assert.equal(code(r), 'resource_not_empty');
    assert.equal((await w.call('DELETE', `/v1/tasks/${child.id}`, { token: ALL, headers: ifm(child.etag) })).status, 204);
    assert.equal((await w.call('DELETE', `/v1/tasks/${parent.id}`, { token: ALL, headers: ifm(parent.etag) })).status, 204);
  });

  test('a project with live tasks is 409; an empty one is deleted; the last live project of an account is never deleted', async () => {
    const p = await newProject();
    const t = await newTask(p.id);
    const busy = await w.call('DELETE', `/v1/projects/${p.id}`, { token: ALL, headers: ifm('"project-v1-1"') });
    assert.equal(busy.status, 409);
    assert.equal(code(busy), 'resource_not_empty');
    await w.call('DELETE', `/v1/tasks/${t.id}`, { token: ALL, headers: ifm(t.etag) });
    assert.equal((await w.call('DELETE', `/v1/projects/${p.id}`, { token: ALL, headers: ifm('"project-v1-1"') })).status, 204);
    assert.equal((await w.get(`/v1/projects/${p.id}`, { token: ALL })).status, 404);

    // a fresh account with ZERO projects can create its first one, and then can never delete it
    const c = await seedUser(w.db.admin);
    const ct = (await mintToken(w.db.admin, c, { scopes: ['projects:read', 'projects:write', 'projects:delete', 'tasks:read', 'tasks:write'] })).token;
    const first = await w.call('POST', '/v1/projects', { token: ct, headers: key(), body: { name: 'Első projektem' } });
    assert.equal(first.status, 201);
    assert.equal(first.json.sort_order, 0);
    const last = await w.call('DELETE', `/v1/projects/${first.json.id}`, { token: ct, headers: ifm('"project-v1-1"') });
    assert.equal(last.status, 409);
    assert.equal(code(last), 'last_project');
    const second = await w.call('POST', '/v1/projects', { token: ct, headers: key(), body: { name: 'Második' } });
    assert.equal((await w.call('DELETE', `/v1/projects/${first.json.id}`, { token: ct, headers: ifm('"project-v1-1"') })).status, 204);
    assert.equal((await w.call('DELETE', `/v1/projects/${second.json.id}`, { token: ct, headers: ifm('"project-v1-1"') })).status, 409);
  });

  test('a token restricted to one project cannot delete another project\'s task', async () => {
    const t = await newTask(w.ids.pA2!);
    const r = await w.call('DELETE', `/v1/tasks/${t.id}`, { token: w.tokens.rwAllow!, headers: ifm(t.etag) });
    assert.equal(r.status, 404);
    assert.equal((await w.get(`/v1/tasks/${t.id}`, { token: ALL })).status, 200);
  });
});

describe('writes and the desktop synchronisation', () => {
  test('an API write is stamped like any other change: version, change_seq, field_versions; the desktop pull sees it and its tombstone', async () => {
    const p = await newProject();
    const t = await newTask(p.id, { title: 'Szinkron' });
    const before = (await w.db.admin.query('select change_seq from public.tasks where id = $1', [t.id])).rows[0].change_seq as string;
    await w.call('PATCH', `/v1/tasks/${t.id}`, { token: ALL, headers: ifm(t.etag), body: { status: 'done' } });
    const row = (await w.db.admin.query('select version, change_seq, field_versions, completed_at from public.tasks where id = $1', [t.id])).rows[0];
    assert.equal(row.version, '2');
    assert.ok(BigInt(row.change_seq) > BigInt(before));
    assert.deepEqual(Object.keys(row.field_versions).sort(), ['completed_at', 'status']);
    await w.call('DELETE', `/v1/tasks/${t.id}`, { token: ALL, headers: ifm('"task-v1-2"') });
    const dev = randomUUID();
    const c = await w.db.admin.connect();
    try {
      await c.query('begin');
      await c.query(`select set_config('request.jwt.claims', $1, true)`, [JSON.stringify({ sub: w.ids.a, role: 'authenticated' })]);
      await c.query('set local role authenticated');
      await c.query(`select public.nexora_register_device($1, 'api test')`, [dev]);
      const pull = (await c.query(`select public.nexora_sync_pull($1, 0, 500) as r`, [dev])).rows[0].r;
      const row2 = (pull.changes as Array<{ entity_type: string; row: any }>).find((x) => x.entity_type === 'task' && x.row.id === t.id);
      assert.ok(row2, 'the task is in the pull');
      assert.notEqual(row2.row.deleted_at, null, 'and so is its deletion');
      await c.query('rollback');
    } finally { c.release(); }
  });
});

describe('limits, logs and the contract', () => {
  test('writes have their own rate limit per client (429 + Retry-After) and do not eat the read budget', async () => {
    const h = w.makeHandler({ config: { rate: { readPerClientPerMinute: 100, readPerOwnerPerMinute: 100, writePerClientPerMinute: 2, writePerOwnerPerMinute: 100, preflightPerAddressPerMinute: 100, authFailuresPerAddressPerMinute: 100 } } });
    const post = (i: number) => h(new Request('http://api.test/v1/projects', { method: 'POST', headers: { authorization: `Bearer ${RW}`, 'content-type': 'application/json', 'idempotency-key': `rl-${randomUUID()}-${i}` }, body: JSON.stringify({ name: `RL ${i}` }) }));
    assert.equal((await post(1)).status, 201);
    assert.equal((await post(2)).status, 201);
    const limited = await post(3);
    assert.equal(limited.status, 429);
    assert.ok(Number(limited.headers.get('retry-after')) >= 1);
    const read = await h(new Request('http://api.test/v1/projects', { headers: { authorization: `Bearer ${RW}` } }));
    assert.equal(read.status, 200);
  });

  test('the owner-wide write cap holds across clients', async () => {
    const h = w.makeHandler({ config: { rate: { readPerClientPerMinute: 100, readPerOwnerPerMinute: 100, writePerClientPerMinute: 100, writePerOwnerPerMinute: 2, preflightPerAddressPerMinute: 100, authFailuresPerAddressPerMinute: 100 } } });
    const post = (tok: string) => h(new Request('http://api.test/v1/projects', { method: 'POST', headers: { authorization: `Bearer ${tok}`, 'content-type': 'application/json', 'idempotency-key': randomUUID() }, body: '{"name":"owner cap"}' }));
    assert.equal((await post(RW)).status, 201);
    assert.equal((await post(ALL)).status, 201);
    assert.equal((await post(RW)).status, 429);
  });

  test('the log carries no body, notes, title or idempotency key', async () => {
    const p = await newProject();
    const k = 'SECRET-IDEM-KEY-' + randomUUID();
    const r = await w.call('POST', '/v1/tasks', { token: RW, headers: { 'idempotency-key': k }, body: { project_id: p.id, title: 'GEHEIM-CIM', notes: 'GEHEIM-JEGYZET' } });
    assert.equal(r.status, 201);
    await w.call('PATCH', `/v1/tasks/${r.json.id}`, { token: RW, headers: ifm(r.headers.get('etag')!), body: { notes: 'GEHEIM-MASIK' } });
    await w.call('POST', '/v1/tasks', { token: RW, headers: { 'idempotency-key': k }, body: { project_id: p.id, title: 'GEHEIM-ELTERO' } });
    const dump = JSON.stringify(w.logs);
    for (const s of ['GEHEIM', 'SECRET-IDEM-KEY', RW, 'nxr_']) assert.ok(!dump.includes(s), `the log leaks ${s}`);
    const entry = w.logs.find((e) => e.method === 'POST' && e.resource_id === r.json.id);
    assert.ok(entry);
    assert.equal(entry.route, '/v1/tasks');
    assert.equal(entry.status, 201);
  });

  test('CORS: writes from an approved origin carry the exposed headers; the preflight lists the write headers per route', async () => {
    const p = await newProject();
    const r = await w.call('POST', '/v1/projects', { token: RW, headers: { ...key(), origin: 'http://localhost:5173' }, body: { name: 'cors' } });
    assert.equal(r.status, 201);
    assert.equal(r.headers.get('access-control-allow-origin'), 'http://localhost:5173');
    assert.match(r.headers.get('access-control-expose-headers') ?? '', /Location/);
    const pre = await w.call('OPTIONS', `/v1/projects/${p.id}`, { headers: { origin: 'http://localhost:5173', 'access-control-request-method': 'PATCH', 'access-control-request-headers': 'if-match,content-type,authorization' } });
    assert.equal(pre.status, 204);
    assert.equal(pre.headers.get('access-control-allow-methods'), 'GET, HEAD, PUT, PATCH, DELETE, OPTIONS');
  });

  test('every status the server answered for a documented write operation is one the contract lists for it', async () => {
    const template: Record<string, string> = {
      '/v1/projects': '/v1/projects', '/v1/tasks': '/v1/tasks', '/v1/projects/{id}': '/v1/projects/{project_id}', '/v1/tasks/{id}': '/v1/tasks/{task_id}',
    };
    assert.ok(w.observed.length > 100, 'the other tests must have produced traffic first');
    const seen = new Set<string>();
    for (const { method, route, status } of w.observed) {
      const path = template[route];
      const op = path && doc.paths[path][method.toLowerCase()];
      if (!op || ['GET', 'HEAD', 'OPTIONS'].includes(method)) continue;
      seen.add(`${method} ${status}`);
      assert.ok(Object.keys(op.responses).includes(String(status)), `${method} ${route} answered ${status}, the contract lists ${Object.keys(op.responses)}`);
    }
    for (const needed of ['POST 201', 'POST 409', 'PATCH 200', 'PATCH 412', 'PUT 200', 'DELETE 204', 'DELETE 428', 'POST 422', 'POST 413', 'POST 415']) assert.ok(seen.has(needed), `the suite never exercised ${needed}`);
  });
});

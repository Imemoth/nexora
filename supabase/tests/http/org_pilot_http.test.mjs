// Organisation pilot (nexora_org): L2 HTTP tests through PostgREST, with real JWTs and a response-dropping proxy.
// Node >= 20, built-in node:test and fetch only (no dependencies).
//
// Two modes, never against a hosted project:
//   CI (disposable Supabase stack): ORG_AUTH_URL set -> users sign up through GoTrue and use the access tokens it issues.
//   local (PostgREST binary + disposable PostgreSQL): ORG_JWT_SECRET set -> tokens are minted locally (HS256).
// Required: ORG_REST_URL (PostgREST root, e.g. http://127.0.0.1:54321/rest/v1), ORG_DB_URL (operator setup only:
// creating the organisations and ageing a stored result for the purge test). Optional: ORG_ANON_KEY (apikey header).
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import crypto from 'node:crypto';
import { execFileSync } from 'node:child_process';

const REST = process.env.ORG_REST_URL;
const AUTH = process.env.ORG_AUTH_URL;
const DB = process.env.ORG_DB_URL;
const ANON = process.env.ORG_ANON_KEY ?? '';
const SECRET = process.env.ORG_JWT_SECRET;
for (const host of [REST, AUTH, DB].filter(Boolean)) {
  if (!/(127\.0\.0\.1|localhost|\/tmp)/.test(host)) throw new Error(`refusing: local endpoints only (${host.replace(/:[^@/]*@/, ':***@')})`);
}
if (!REST || !DB || !(AUTH || SECRET)) throw new Error('ORG_REST_URL, ORG_DB_URL and ORG_AUTH_URL or ORG_JWT_SECRET are required');

// ---------------------------------------------------------------------------------------------------------- helpers
const psql = (sql) => execFileSync('psql', [DB, '-v', 'ON_ERROR_STOP=1', '-qtAc', sql], { encoding: 'utf8' }).trim();
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

// UUIDv7 with the timestamp now + offMs (the server accepts [now - 24 h, now + 5 min]).
function rid(offMs = 0) {
  const b = crypto.randomBytes(16);
  const ms = BigInt(Date.now() + offMs);
  for (let i = 0; i < 6; i++) b[i] = Number((ms >> BigInt(8 * (5 - i))) & 0xffn);
  b[6] = 0x70 | (b[6] & 0x0f); b[8] = 0x80 | (b[8] & 0x3f);
  const h = b.toString('hex');
  return `${h.slice(0, 8)}-${h.slice(8, 12)}-${h.slice(12, 16)}-${h.slice(16, 20)}-${h.slice(20)}`;
}

function mint(sub) {
  const enc = (o) => Buffer.from(JSON.stringify(o)).toString('base64url');
  const now = Math.floor(Date.now() / 1000);
  const body = `${enc({ alg: 'HS256', typ: 'JWT' })}.${enc({ sub, role: 'authenticated', aud: 'authenticated', is_anonymous: false, iat: now, exp: now + 3600 })}`;
  return `${body}.${crypto.createHmac('sha256', SECRET).update(body).digest('base64url')}`;
}

async function user(name) {
  const email = `${name}-${crypto.randomBytes(4).toString('hex')}@example.test`;
  if (AUTH) {
    const r = await fetch(`${AUTH}/signup`, { method: 'POST', headers: { apikey: ANON, 'content-type': 'application/json' },
      body: JSON.stringify({ email, password: `pw-${crypto.randomBytes(12).toString('hex')}` }) });
    const j = await r.json();
    assert.equal(r.status, 200, `signup ${name}: ${r.status}`);
    return { name, email, id: j.user?.id ?? j.id, token: j.access_token };
  }
  const id = crypto.randomUUID();
  psql(`insert into auth.users (id, email) values ('${id}', '${email}')`);
  return { name, email, id, token: mint(id) };
}

// One RPC call. Resolves to { ok, status, body } or, when the connection dies before an answer, { unknown: true }.
async function rpc(u, fn, args, { base = REST, drop = false } = {}) {
  const headers = { 'content-type': 'application/json', authorization: `Bearer ${u.token}` };
  if (ANON) headers.apikey = ANON;
  if (drop) headers['x-test-drop-response'] = '1';
  try {
    const r = await fetch(`${base}/rpc/nexora_org_${fn}`, { method: 'POST', headers, body: JSON.stringify(args) });
    const text = await r.text();
    return { ok: r.ok, status: r.status, body: text ? JSON.parse(text) : null };
  } catch (e) {
    return { unknown: true, error: String(e.cause?.code ?? e.message) };
  }
}
const code = (r) => r.body?.code;

// What a client shows for one save attempt. An answer that never arrived is neither success nor failure.
function saveState(r) {
  if (r.unknown) return 'unknown';
  if (r.ok) return 'saved';
  return { NXG04: 'conflict', NXG01: 'no_access', NXG02: 'read_only', NXG10: 'read_only' }[code(r)] ?? 'error';
}

// The open-view contract: the view keeps its rows only while the server confirms access; the first successful
// permission check that says "no access" (NXG01) empties it. A network failure is not a check: rows stay, marked stale.
class OpenProjectView {
  constructor(u, project) { this.u = u; this.project = project; this.rows = []; this.state = 'empty'; }
  async refresh() {
    const r = await rpc(this.u, 'project_tasks', { p_project: this.project });
    if (r.unknown) { this.state = 'stale'; return this; }
    if (r.ok) { this.rows = r.body.tasks; this.state = 'live'; return this; }
    if (code(r) === 'NXG01') { this.rows = []; this.state = 'no_access'; return this; }
    this.state = 'error'; return this;
  }
}

// Response-dropping proxy: forwards the request, lets the server finish (commit), then kills the client socket.
let proxy; let PROXY;
function startProxy() {
  const target = new URL(REST);
  proxy = http.createServer((req, res) => {
    const drop = req.headers['x-test-drop-response'] === '1';
    const headers = { ...req.headers, host: target.host };
    delete headers['x-test-drop-response'];
    const up = http.request({ hostname: target.hostname, port: target.port, method: req.method,
      path: target.pathname.replace(/\/$/, '') + req.url, headers }, (ur) => {
      const chunks = [];
      ur.on('data', (c) => chunks.push(c));
      ur.on('end', () => {
        if (drop) { req.socket.destroy(); return; }
        res.writeHead(ur.statusCode, ur.headers); res.end(Buffer.concat(chunks));
      });
    });
    up.on('error', () => req.socket.destroy());
    req.pipe(up);
  });
  return new Promise((r) => proxy.listen(0, '127.0.0.1', () => { PROXY = `http://127.0.0.1:${proxy.address().port}`; r(); }));
}

// ---------------------------------------------------------------------------------------------------------- fixture
let hajni, eva, anna, bela, bori, orgA, orgB, project, conf, task;
before(async () => {
  await startProxy();
  [hajni, eva, anna, bela, bori] = [await user('hajni'), await user('eva'), await user('anna'), await user('bela'), await user('bori')];
  orgA = psql(`select nexora_org.create_org('Alfa HTTP (teszt)', '${hajni.id}')`);
  orgB = psql(`select nexora_org.create_org('Béta HTTP (teszt)', '${bela.id}')`);
  for (const u of [eva, anna]) {
    const r = await rpc(hajni, 'admin_member_add', { p_org: orgA, p_email: u.email, p_role: 'member', p_request_id: rid() });
    assert.equal(r.status, 200, JSON.stringify(r.body));
  }
  assert.equal((await rpc(bela, 'admin_member_add', { p_org: orgB, p_email: bori.email, p_role: 'member', p_request_id: rid() })).status, 200);
  project = (await rpc(hajni, 'admin_project_create', { p_org: orgA, p_name: 'Beszerzés', p_request_id: rid() })).body.project.id;
  conf = (await rpc(hajni, 'admin_project_create', { p_org: orgA, p_name: 'Bérügyek', p_request_id: rid() })).body.project.id;
});
after(() => proxy?.close());

// ------------------------------------------------------------------------------------------------------------ tests
test('A1: before a grant the project does not exist for Éva; after it she reads it', async () => {
  assert.equal(code(await rpc(eva, 'project_tasks', { p_project: project })), 'NXG01');
  const g = await rpc(hajni, 'admin_grant', { p_project: project, p_user: eva.id, p_role: 'editor', p_request_id: rid() });
  assert.equal(g.status, 200);
  const r = await rpc(eva, 'project_tasks', { p_project: project });
  assert.equal(r.status, 200); assert.deepEqual(r.body.tasks, []);
  await rpc(hajni, 'admin_grant', { p_project: project, p_user: anna.id, p_role: 'editor', p_request_id: rid() });
});

test('K4 + ST1: create, assign to self, "assigned to me", status change', async () => {
  const c = await rpc(eva, 'task_create', { p_project: project, p_input: { title: 'Ajánlatkérés' }, p_request_id: rid() });
  assert.equal(c.status, 200); task = c.body.task;
  const a = await rpc(eva, 'task_assign', { p_task: task.id, p_base_version: Number(task.version), p_assignee: eva.id, p_request_id: rid() });
  assert.equal(a.status, 200); task = a.body.task;
  const mine = await rpc(eva, 'assigned_to_me', { p_org: orgA });
  assert.deepEqual(mine.body.map((t) => t.id), [task.id]);
  const s = await rpc(eva, 'task_update', { p_task: task.id, p_base_version: Number(task.version), p_patch: { status: 'in_progress' }, p_request_id: rid() });
  assert.equal(s.status, 200); assert.equal(s.body.task.status, 'in_progress'); task = s.body.task;
  // assignment gives no access: Bori (other org) cannot be assigned; the answer does not reveal whether she exists
  const x = await rpc(eva, 'task_assign', { p_task: task.id, p_base_version: Number(task.version), p_assignee: bori.id, p_request_id: rid() });
  const y = await rpc(eva, 'task_assign', { p_task: task.id, p_base_version: Number(task.version), p_assignee: crypto.randomUUID(), p_request_id: rid() });
  assert.equal(code(x), 'NXG03'); assert.deepEqual({ ...x.body }, { ...y.body });
});

test('C1: stale write is a conflict with the current row, nothing is merged; retry after reload works', async () => {
  const base = Number(task.version);
  const first = await rpc(anna, 'task_update', { p_task: task.id, p_base_version: base, p_patch: { notes: 'Anna megjegyzése' }, p_request_id: rid() });
  assert.equal(first.status, 200);
  const stale = await rpc(eva, 'task_update', { p_task: task.id, p_base_version: base, p_patch: { priority: 'high' }, p_request_id: rid() });
  assert.equal(saveState(stale), 'conflict');
  const current = JSON.parse(stale.body.details);
  assert.equal(current.notes, 'Anna megjegyzése'); assert.equal(current.priority, 'none');
  const retry = await rpc(eva, 'task_update', { p_task: task.id, p_base_version: Number(current.version), p_patch: { priority: 'high' }, p_request_id: rid() });
  assert.equal(saveState(retry), 'saved'); task = retry.body.task;
});

test('I3: lost response -> unknown (neither saved nor failed); replay of the same request_id gives the stored answer once', async () => {
  const req = rid(); const base = Number(task.version);
  const args = { p_task: task.id, p_base_version: base, p_patch: { notes: 'elveszett válasz' }, p_request_id: req };
  const lost = await rpc(eva, 'task_update', args, { base: PROXY, drop: true });
  assert.equal(saveState(lost), 'unknown');
  const replay = await rpc(eva, 'task_update', args);
  assert.equal(saveState(replay), 'saved');
  assert.equal(Number(replay.body.task.version), base + 1, 'executed exactly once');
  const again = await rpc(eva, 'task_update', args);
  assert.deepEqual(again.body, replay.body);
  const reuse = await rpc(eva, 'task_update', { ...args, p_patch: { notes: 'más' } });
  assert.equal(code(reuse), 'NXG05');
  task = replay.body.task;
});

test('X1: another organisation sees nothing and cannot write', async () => {
  assert.equal(code(await rpc(bori, 'project_tasks', { p_project: project })), 'NXG01');
  assert.equal(code(await rpc(bori, 'task_update', { p_task: task.id, p_base_version: Number(task.version), p_patch: { notes: 'x' }, p_request_id: rid() })), 'NXG01');
  assert.equal(code(await rpc(bela, 'admin_grant', { p_project: project, p_user: bori.id, p_role: 'editor', p_request_id: rid() })), 'NXG01');
  assert.deepEqual((await rpc(bori, 'my_orgs', {})).body.map((o) => o.id), [orgB]);
});

test('N: admin sees neutral name + grantees only; self-grant is audited', async () => {
  const ap = await rpc(hajni, 'admin_projects', { p_org: orgA });
  const keys = new Set(ap.body.flatMap((p) => Object.keys(p)));
  assert.deepEqual([...keys].sort(), ['created_at', 'grants', 'id', 'is_archived', 'name', 'version']);
  assert.equal(code(await rpc(hajni, 'project_tasks', { p_project: conf })), 'NXG01');
  assert.equal((await rpc(hajni, 'admin_grant', { p_project: conf, p_user: hajni.id, p_role: 'viewer', p_request_id: rid() })).status, 200);
  const audit = await rpc(hajni, 'admin_audit', { p_org: orgA, p_limit: 5 });
  assert.equal(audit.body[0].action, 'grant.self');
  assert.equal((await rpc(hajni, 'project_tasks', { p_project: conf })).status, 200);
});

test('R1/R2/I5: revocation empties the open view at the next check; no new write and no stored answer after it', async () => {
  const view = await new OpenProjectView(eva, project).refresh();
  assert.equal(view.state, 'live'); assert.ok(view.rows.length > 0);
  // a write whose response is lost, then the revocation, then the client retries the same request
  const req = rid();
  const args = { p_task: task.id, p_base_version: Number(task.version), p_patch: { notes: 'visszavonás előtt' }, p_request_id: req };
  assert.equal(saveState(await rpc(eva, 'task_update', args, { base: PROXY, drop: true })), 'unknown');
  const rv = await rpc(hajni, 'admin_revoke', { p_project: project, p_user: eva.id, p_request_id: rid() });
  assert.equal(rv.status, 200);
  // the open view still shows rows until the next successful check; that check empties it
  assert.ok(view.rows.length > 0);
  await view.refresh();
  assert.equal(view.state, 'no_access'); assert.deepEqual(view.rows, []);
  const replay = await rpc(eva, 'task_update', args);
  assert.equal(saveState(replay), 'no_access', 'the stored answer is not handed out after revocation');
  assert.ok(!JSON.stringify(replay.body).includes('visszavonás előtt'));
  const fresh = await rpc(eva, 'task_update', { ...args, p_base_version: Number(task.version) + 1, p_patch: { notes: 'új' }, p_request_id: rid() });
  assert.equal(saveState(fresh), 'no_access');
  assert.deepEqual((await rpc(eva, 'assigned_to_me', { p_org: orgA })).body, []);
  // the assignment stays, flagged, for the people who still have access
  const seen = (await rpc(anna, 'project_tasks', { p_project: project })).body.tasks.find((t) => t.id === task.id);
  assert.equal(seen.assignee_id, eva.id); assert.equal(seen.assignee_has_access, false);
});

test('R (concurrent): a write racing a revocation either commits before it or is refused; never after', async () => {
  await rpc(hajni, 'admin_grant', { p_project: project, p_user: eva.id, p_role: 'editor', p_request_id: rid() });
  const cur = (await rpc(anna, 'project_tasks', { p_project: project })).body.tasks.find((t) => t.id === task.id);
  const w = rpc(eva, 'task_update', { p_task: task.id, p_base_version: Number(cur.version), p_patch: { notes: 'verseny' }, p_request_id: rid() });
  const v = rpc(hajni, 'admin_revoke', { p_project: project, p_user: eva.id, p_request_id: rid() });
  const [wr, vr] = await Promise.all([w, v]);
  assert.equal(vr.status, 200);
  const row = psql(`select notes || '|' || updated_at::text || '|' || (select max(at)::text from nexora_org.audit where action = 'revoke' and subject_user_id = '${eva.id}') from nexora_org.tasks where id = '${task.id}'`);
  const [notes, updatedAt, revokedAt] = row.split('|');
  if (wr.ok) {
    assert.equal(notes, 'verseny');
    assert.ok(new Date(updatedAt) <= new Date(revokedAt), 'a successful write must precede the revocation');
  } else {
    assert.equal(code(wr), 'NXG01'); assert.notEqual(notes, 'verseny');
  }
});

test('I6/I7: expired id refused; after the result store is purged a late retry does not start as a new write', async () => {
  assert.equal(code(await rpc(anna, 'task_update', { p_task: task.id, p_base_version: 1, p_patch: { notes: 'x' }, p_request_id: rid(-(24 * 3600e3) - 60e3) })), 'NXG06');
  // an id 4 s inside the 24 h window: write succeeds and is stored
  const cur = (await rpc(anna, 'project_tasks', { p_project: project })).body.tasks.find((t) => t.id === task.id);
  const req = rid(-(24 * 3600e3) + 4000);
  const args = { p_task: task.id, p_base_version: Number(cur.version), p_patch: { notes: 'késői ismétlés próbája' }, p_request_id: req };
  const first = await rpc(anna, 'task_update', args);
  assert.equal(first.status, 200);
  // operator: age the stored result past 25 h and purge it
  psql(`update nexora_org.write_results set created_at = now() - interval '26 hours' where request_id = '${req}'`);
  assert.equal(psql('select nexora_org.purge_write_results()'), '1');
  assert.equal(psql(`select count(*) from nexora_org.write_results where request_id = '${req}'`), '0');
  await sleep(5000);   // the id's own timestamp is now older than 24 h
  const late = await rpc(anna, 'task_update', args);
  assert.equal(code(late), 'NXG06', 'late retry is refused as expired');
  assert.equal(psql(`select version from nexora_org.tasks where id = '${task.id}'`), String(Number(cur.version) + 1), 'not executed again');
});

test('S1: anonymous key alone cannot call the wrappers; tables are not exposed', async () => {
  const headers = { 'content-type': 'application/json' };
  if (ANON) { headers.apikey = ANON; headers.authorization = `Bearer ${ANON}`; }
  const r = await fetch(`${REST}/rpc/nexora_org_my_orgs`, { method: 'POST', headers, body: '{}' });
  assert.ok([401, 403].includes(r.status), `anon status ${r.status}`);
  const t = await fetch(`${REST}/tasks?select=id&limit=1`, { headers: { ...headers, authorization: `Bearer ${eva.token}`, 'accept-profile': 'nexora_org' } });
  assert.ok(t.status >= 400, `nexora_org schema must not be exposed (status ${t.status})`);
});

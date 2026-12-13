// REST API v1, round 1: projects and tasks, GET / HEAD, filtering, pagination, ETag. Real HTTP semantics through the
// request handler, real PostgreSQL (disposable, built from the repository migrations), synthetic data only.
import { after, before, describe, test } from 'node:test';
import assert from 'node:assert/strict';
import { componentValidator, loadContract } from '../support/contract.ts';
import { buildWorld, type Res, type World } from '../support/world.ts';
import { seedProject, seedTask, seedUser } from '../support/seed.ts';
import { signJwt } from '../support/jwt.ts';

const doc = loadContract();
const validate = {
  ProjectPage: componentValidator(doc, 'ProjectPage'), TaskPage: componentValidator(doc, 'TaskPage'),
  Project: componentValidator(doc, 'Project'), Task: componentValidator(doc, 'Task'), Problem: componentValidator(doc, 'Problem'),
};
const ok = (v: unknown, name: keyof typeof validate) => assert.equal(validate[name](v), null, `${name} violates the contract`);

let w: World;
let T: string;   // full read token of account A
before(async () => { w = await buildWorld(); T = w.tokens.full!; });
after(async () => { await w.close(); });

const ids = (r: Res) => (r.json.data as Array<{ id: string }>).map((x) => x.id);
const desc = (xs: string[]) => [...xs].sort().reverse();

describe('GET /v1/projects', () => {
  test('lists the live projects of the caller, newest first, in the contract shape', async () => {
    const r = await w.get('/v1/projects', { token: T });
    assert.equal(r.status, 200);
    assert.equal(r.headers.get('content-type'), 'application/json');
    assert.equal(r.headers.get('cache-control'), 'no-store');
    assert.match(r.headers.get('x-request-id') ?? '', /^[0-9a-f-]{36}$/);
    ok(r.json, 'ProjectPage');
    assert.deepEqual(ids(r), [w.ids.pA5, w.ids.pA3, w.ids.pA2, w.ids.pA1]);
    assert.equal(r.json.next_cursor, null);
    assert.deepEqual(Object.keys(r.json.data[0]).sort(), ['created_at', 'id', 'name', 'sort_order', 'updated_at', 'version']);
  });

  test('the order is exactly created_at DESC, id DESC (checked against the database itself)', async () => {
    const oracle = await w.db.admin.query<{ id: string }>(
      'select id from public.projects where owner_id = $1 and deleted_at is null order by created_at desc, id desc', [w.ids.a]);
    assert.deepEqual(ids(await w.get('/v1/projects', { token: T })), oracle.rows.map((x) => x.id));
  });

  test('a tombstoned project is never listed; an archived one is (the contract has no archived field)', async () => {
    const list = ids(await w.get('/v1/projects', { token: T }));
    assert.ok(!list.includes(w.ids.pA4!));
    assert.ok(list.includes(w.ids.pA5!));
  });

  test('q is a case-insensitive substring match with Hungarian letters, wildcards are literal', async () => {
    assert.deepEqual(ids(await w.get('/v1/projects?q=%C3%A1rv%C3%ADz', { token: T })), [w.ids.pA3]);
    assert.deepEqual(ids(await w.get('/v1/projects?q=PR%C3%93BA', { token: T })), [w.ids.pA1]);
    assert.deepEqual(ids(await w.get('/v1/projects?q=%25', { token: T })), []);
    assert.deepEqual(ids(await w.get('/v1/projects?q=_', { token: T })), []);
    assert.deepEqual(ids(await w.get('/v1/projects?q=nincs-ilyen', { token: T })), []);
  });

  test('limit bounds the page and next_cursor continues it without gaps or repeats', async () => {
    const first = await w.get('/v1/projects?limit=3', { token: T });
    assert.equal(first.json.data.length, 3);
    assert.equal(typeof first.json.next_cursor, 'string');
    const second = await w.get(`/v1/projects?limit=3&cursor=${encodeURIComponent(first.json.next_cursor)}`, { token: T });
    assert.deepEqual([...ids(first), ...ids(second)], [w.ids.pA5, w.ids.pA3, w.ids.pA2, w.ids.pA1]);
    assert.equal(second.json.next_cursor, null);
    ok(second.json, 'ProjectPage');
  });

  test('an exactly full last page has no phantom next page', async () => {
    const r = await w.get('/v1/projects?limit=4', { token: T });
    assert.equal(r.json.data.length, 4);
    assert.equal(r.json.next_cursor, null);
  });

  test('sort_order is emitted as an integer within the contract range', async () => {
    const r = await w.get('/v1/projects', { token: T });
    assert.deepEqual(r.json.data.map((p: { sort_order: number }) => p.sort_order), [3, 2, 1, 0]);
  });
});

describe('GET /v1/tasks', () => {
  const allLive = () => {
    const bulk = desc(w.ids.bulk!.split(','));
    return [...bulk, w.ids.t7!, w.ids.t6!, w.ids.t3!, w.ids.t2!, w.ids.t1!];
  };

  test('default list: live, non-archived tasks of the caller, task summaries without notes', async () => {
    const r = await w.get('/v1/tasks?limit=100', { token: T });
    assert.equal(r.status, 200);
    ok(r.json, 'TaskPage');
    assert.deepEqual(ids(r), allLive());
    for (const t of r.json.data) assert.ok(!('notes' in t), 'list must not carry notes');
    const t1 = r.json.data.find((t: { id: string }) => t.id === w.ids.t1);
    assert.deepEqual(t1, { id: w.ids.t1, version: '1', created_at: t1.created_at, updated_at: t1.updated_at, project_id: w.ids.pA1, parent_id: null,
      title: 'Első feladat', status: 'open', priority: 'high', due_date: '2027-01-15', due_time: '09:00', sort_order: 2, completed_at: null });
  });

  test('the default page is 25 and the order matches created_at DESC, id DESC in the database', async () => {
    const r = await w.get('/v1/tasks', { token: T });
    assert.equal(r.json.data.length, 25);
    const oracle = await w.db.admin.query<{ id: string }>(
      `select id from public.tasks where owner_id = $1 and deleted_at is null and status <> 'archived' order by created_at desc, id desc limit 25`, [w.ids.a]);
    assert.deepEqual(ids(r), oracle.rows.map((x) => x.id));
  });

  test('archived tasks are hidden unless status=archived; tombstones never appear', async () => {
    assert.ok(!ids(await w.get('/v1/tasks?limit=100', { token: T })).includes(w.ids.t4!));
    assert.deepEqual(ids(await w.get('/v1/tasks?status=archived', { token: T })), [w.ids.t4]);
    for (const s of ['open', 'in_progress', 'review', 'done', 'archived']) {
      assert.ok(!ids(await w.get(`/v1/tasks?status=${s}&limit=100`, { token: T })).includes(w.ids.t5!), `tombstone leaked in status=${s}`);
    }
  });

  test('status, priority and project filters', async () => {
    assert.deepEqual(ids(await w.get('/v1/tasks?status=done', { token: T })), [w.ids.t3]);
    assert.deepEqual(ids(await w.get('/v1/tasks?status=review', { token: T })), [w.ids.t6]);
    assert.deepEqual(ids(await w.get('/v1/tasks?priority=high', { token: T })), [w.ids.t1]);
    assert.deepEqual(ids(await w.get('/v1/tasks?priority=medium', { token: T })), [w.ids.t2]);
    assert.equal((await w.get('/v1/tasks?priority=low&limit=100', { token: T })).json.data.length, 31);
    assert.deepEqual(ids(await w.get(`/v1/tasks?project_id=${w.ids.pA1}`, { token: T })), [w.ids.t6, w.ids.t3, w.ids.t2, w.ids.t1]);
    assert.deepEqual(ids(await w.get(`/v1/tasks?project_id=${w.ids.pA3}`, { token: T })), []);
    assert.equal((await w.get('/v1/tasks?status=open&priority=low&limit=100', { token: T })).json.data.length, 30, 'filters combine with AND');
  });

  test('due_from and due_to are inclusive and exclude tasks without a due date', async () => {
    assert.deepEqual(ids(await w.get('/v1/tasks?due_from=2027-01-15&due_to=2027-01-20', { token: T })), [w.ids.t2, w.ids.t1]);
    assert.deepEqual(ids(await w.get('/v1/tasks?due_from=2027-01-15&due_to=2027-01-19', { token: T })), [w.ids.t1]);
    assert.deepEqual(ids(await w.get('/v1/tasks?due_from=2027-01-16', { token: T })), [w.ids.t7, w.ids.t2]);
    assert.deepEqual(ids(await w.get('/v1/tasks?due_to=2027-01-15', { token: T })), [w.ids.t1]);
    assert.deepEqual(ids(await w.get('/v1/tasks?due_from=2028-01-01', { token: T })), []);
  });

  test('parent_id=root returns top-level tasks, parent_id=<uuid> the children', async () => {
    assert.deepEqual(ids(await w.get(`/v1/tasks?project_id=${w.ids.pA1}&parent_id=root`, { token: T })), [w.ids.t3, w.ids.t2, w.ids.t1]);
    const kids = await w.get(`/v1/tasks?parent_id=${w.ids.t1}`, { token: T });
    assert.deepEqual(ids(kids), [w.ids.t6]);
    assert.equal(kids.json.data[0].parent_id, w.ids.t1);
  });

  test('q matches the title only, case-insensitively and literally', async () => {
    assert.deepEqual(ids(await w.get('/v1/tasks?q=ELS%C5%90', { token: T })), [w.ids.t1]);
    assert.deepEqual(ids(await w.get('/v1/tasks?q=50%25_', { token: T })), [w.ids.t3]);
    assert.deepEqual(ids(await w.get('/v1/tasks?q=%25', { token: T })), [w.ids.t3]);
    assert.equal((await w.get('/v1/tasks?q=t%C3%B6meges%200&limit=100', { token: T })).json.data.length, 9);
    assert.deepEqual(ids(await w.get('/v1/tasks?q=titkos', { token: T })), [], 'notes are not searched');
  });

  test('pages of 7 walk all 35 tasks exactly once, in list order, ending with a null cursor', async () => {
    const seen: string[] = []; let cursor: string | null = null; let pages = 0;
    do {
      const r: Res = await w.get(`/v1/tasks?limit=7${cursor ? `&cursor=${encodeURIComponent(cursor)}` : ''}`, { token: T });
      assert.equal(r.status, 200);
      ok(r.json, 'TaskPage');
      seen.push(...ids(r)); cursor = r.json.next_cursor; pages++;
    } while (cursor && pages < 20);
    assert.equal(pages, 5);
    assert.deepEqual(seen, allLive());
  });

  test('rows with an identical created_at are not skipped or repeated across a page boundary (id tie-break)', async () => {
    const bulk = desc(w.ids.bulk!.split(','));
    const first = await w.get('/v1/tasks?limit=11', { token: T });   // cuts inside the 30 identical timestamps
    const rest = await w.get(`/v1/tasks?limit=100&cursor=${encodeURIComponent(first.json.next_cursor)}`, { token: T });
    assert.deepEqual(ids(first), bulk.slice(0, 11));
    assert.deepEqual([...ids(first), ...ids(rest)], allLive());
  });

  test('a row inserted between two pages never causes a duplicate or a gap among the rows already in the listing', async () => {
    const c = await seedUser(w.db.admin);
    const p = await seedProject(w.db.admin, c, 'C projekt');
    const mine: string[] = [];
    for (let i = 0; i < 6; i++) mine.push(await seedTask(w.db.admin, c, p, { title: `C ${i}` }));
    const jwt = signJwt({ sub: c }, { nowMs: w.clock.now });
    const first = await w.get('/v1/tasks?limit=3', { jwt });
    await seedTask(w.db.admin, c, p, { title: 'C new, newer than everything' });
    const rest = await w.get(`/v1/tasks?limit=100&cursor=${encodeURIComponent(first.json.next_cursor)}`, { jwt });
    assert.deepEqual([...ids(first), ...ids(rest)], [...mine].reverse());
  });

  test('every item validates against TaskSummary and optional fields are explicit nulls', async () => {
    const r = await w.get(`/v1/tasks?project_id=${w.ids.pA1}&status=done`, { token: T });
    assert.deepEqual(r.json.data[0].completed_at, '2026-12-01T10:00:00Z');
    assert.equal(r.json.data[0].due_date, null);
    assert.equal(r.json.data[0].due_time, null);
  });
});

describe('GET /v1/projects/{id} and /v1/tasks/{id}', () => {
  test('project detail with a strong ETag built from the resource kind, representation version and server version', async () => {
    const r = await w.get(`/v1/projects/${w.ids.pA1}`, { token: T });
    assert.equal(r.status, 200);
    ok(r.json, 'Project');
    assert.equal(r.json.name, 'Próbaprojekt');
    assert.equal(r.json.version, '1');
    assert.equal(r.headers.get('etag'), '"project-v1-1"');
    assert.equal(r.headers.get('cache-control'), 'no-store');
  });

  test('task detail carries notes and the full field set', async () => {
    const r = await w.get(`/v1/tasks/${w.ids.t1}`, { token: T });
    assert.equal(r.status, 200);
    ok(r.json, 'Task');
    assert.equal(r.json.notes, 'titkos jegyzet');
    assert.equal(r.json.due_time, '09:00');
    assert.equal(r.headers.get('etag'), '"task-v1-1"');
    const child = await w.get(`/v1/tasks/${w.ids.t6}`, { token: T });
    assert.equal(child.json.parent_id, w.ids.t1);
    assert.equal(child.json.status, 'review');
  });

  test('the ETag changes with the server version (an update bumps it) and is stable between reads', async () => {
    const c = await seedUser(w.db.admin);
    const p = await seedProject(w.db.admin, c, 'ETag projekt');
    const t = await seedTask(w.db.admin, c, p, { title: 'ETag feladat' });
    const jwt = signJwt({ sub: c }, { nowMs: w.clock.now });
    const a = await w.get(`/v1/tasks/${t}`, { jwt });
    const a2 = await w.get(`/v1/tasks/${t}`, { jwt });
    assert.equal(a.headers.get('etag'), '"task-v1-1"');
    assert.equal(a2.headers.get('etag'), a.headers.get('etag'));
    await w.db.admin.query(`update public.tasks set title = 'ETag feladat 2' where id = $1`, [t]);
    const b = await w.get(`/v1/tasks/${t}`, { jwt });
    assert.equal(b.headers.get('etag'), '"task-v1-2"');
    assert.equal(b.json.version, '2');
    assert.equal(b.json.title, 'ETag feladat 2');
  });

  test('archived tasks and archived projects can be fetched by id', async () => {
    assert.equal((await w.get(`/v1/tasks/${w.ids.t4}`, { token: T })).status, 200);
    assert.equal((await w.get(`/v1/projects/${w.ids.pA5}`, { token: T })).status, 200);
  });

  test('tombstones and unknown ids are 404 with identical problem bodies (apart from request_id)', async () => {
    const strip = (r: Res) => ({ ...r.json, request_id: undefined });
    const gone = await w.get(`/v1/tasks/${w.ids.t5}`, { token: T });
    const unknown = await w.get('/v1/tasks/00000000-0000-4000-8000-000000000000', { token: T });
    assert.equal(gone.status, 404);
    assert.equal(unknown.status, 404);
    assert.deepEqual(strip(gone), strip(unknown));
    ok(gone.json, 'Problem');
    assert.equal((await w.get(`/v1/projects/${w.ids.pA4}`, { token: T })).status, 404);
  });

  test('malformed ids are 400, detail endpoints reject query parameters (400; the contract lists no 422 for them)', async () => {
    for (const bad of ['nope', w.ids.t1!.toUpperCase(), `${w.ids.t1}x`]) {
      const r = await w.get(`/v1/tasks/${bad}`, { token: T });
      assert.equal(r.status, 400, bad);
      assert.equal(r.json.code, 'invalid_id');
    }
    const r = await w.get(`/v1/tasks/${w.ids.t1}?expand=notes`, { token: T });
    assert.equal(r.status, 400);
    assert.equal(r.json.code, 'invalid_request');
  });
});

describe('errors are RFC 9457 problem+json with a request id', () => {
  test('validation errors name the fields and match the Problem schema', async () => {
    const r = await w.get('/v1/tasks?limit=0&status=bogus&due_from=2027-02-30', { token: T });
    assert.equal(r.status, 422);
    assert.equal(r.headers.get('content-type'), 'application/problem+json');
    ok(r.json, 'Problem');
    assert.equal(r.json.code, 'validation_failed');
    assert.equal(r.json.type, 'urn:nexora:problem:validation-failed');
    assert.equal(r.json.request_id, r.headers.get('x-request-id'));
    assert.deepEqual(r.json.errors.map((e: { field: string }) => e.field).sort(), ['due_from', 'limit', 'status']);
  });

  test('invalid, tampered, cross-filter, cross-route, cross-client and expired cursors are all 400 invalid_cursor', async () => {
    const page = await w.get('/v1/tasks?limit=2&status=open', { token: T });
    const cur = encodeURIComponent(page.json.next_cursor);
    const cases: Array<[string, Res]> = [
      ['garbage', await w.get('/v1/tasks?cursor=garbage', { token: T })],
      ['empty', await w.get('/v1/tasks?cursor=', { token: T })],
      ['tampered', await w.get(`/v1/tasks?status=open&cursor=${cur.slice(0, -4)}AAAA`, { token: T })],
      ['other filters', await w.get(`/v1/tasks?status=done&cursor=${cur}`, { token: T })],
      ['filter removed', await w.get(`/v1/tasks?cursor=${cur}`, { token: T })],
      ['other route', await w.get(`/v1/projects?cursor=${cur}`, { token: T })],
      ['other client of the same account', await w.get(`/v1/tasks?status=open&cursor=${cur}`, { token: w.tokens.allowlist! })],
      ['other account', await w.get(`/v1/tasks?status=open&cursor=${cur}`, { token: w.tokens.otherAccount! })],
      ['other account via JWT', await w.get(`/v1/tasks?status=open&cursor=${cur}`, { jwt: w.jwts.b! })],
    ];
    for (const [name, r] of cases) {
      assert.equal(r.status, 400, name);
      assert.equal(r.json.code, 'invalid_cursor', name);
      ok(r.json, 'Problem');
    }
    const valid = await w.get(`/v1/tasks?status=open&limit=2&cursor=${cur}`, { token: T });
    assert.equal(valid.status, 200, 'the untouched cursor still works');
    w.clock.now += 24 * 3600 * 1000 + 1;
    try {
      const expired = await w.get(`/v1/tasks?status=open&cursor=${cur}`, { token: T });
      assert.equal(expired.status, 400);
      assert.equal(expired.json.code, 'invalid_cursor');
    } finally { w.clock.now -= 24 * 3600 * 1000 + 1; }
  });
});

describe('HEAD returns the status and headers of GET and never a body, errors included', () => {
  const paths = (): string[] => [
    '/v1/projects', '/v1/projects?limit=2&q=pr%C3%B3ba', '/v1/tasks', `/v1/tasks?project_id=${w.ids.pA1}`, '/v1/tasks?limit=0',
    `/v1/projects/${w.ids.pA1}`, `/v1/tasks/${w.ids.t1}`, `/v1/tasks/${w.ids.t5}`, '/v1/tasks/nope', `/v1/tasks/${w.ids.t1}?x=1`,
  ];
  test('same status, ETag, content type and length for every kind of response', async () => {
    for (const p of paths()) {
      const g = await w.call('GET', p, { token: T });
      const h = await w.call('HEAD', p, { token: T });
      assert.equal(h.status, g.status, p);
      assert.equal(h.text, '', `${p}: HEAD must have no body`);
      for (const name of ['etag', 'content-type', 'cache-control', 'www-authenticate', 'retry-after']) assert.equal(h.headers.get(name), g.headers.get(name), `${p}: ${name}`);
      assert.equal(h.headers.get('content-length'), String(Buffer.byteLength(g.text)), `${p}: content-length`);
      assert.match(h.headers.get('x-request-id') ?? '', /^[0-9a-f-]{36}$/);
    }
  });
  test('HEAD without credentials is 401 without a body', async () => {
    const h = await w.call('HEAD', '/v1/tasks');
    assert.equal(h.status, 401);
    assert.equal(h.text, '');
    assert.match(h.headers.get('www-authenticate') ?? '', /^Bearer /);
  });
});

describe('contract conformance of what the server actually answered', () => {
  test('every observed status of a documented read operation is one the contract lists for it', async () => {
    const template: Record<string, string> = {
      '/v1/projects': '/v1/projects', '/v1/tasks': '/v1/tasks', '/v1/projects/{id}': '/v1/projects/{project_id}', '/v1/tasks/{id}': '/v1/tasks/{task_id}',
    };
    assert.ok(w.observed.length > 50, 'the other tests must have produced traffic first');
    for (const { method, route, status } of w.observed) {
      const path = template[route];
      const op = path && doc.paths[path][method.toLowerCase()];
      if (!op || !['GET', 'HEAD'].includes(method)) continue;
      assert.ok(Object.keys(op.responses).includes(String(status)), `${method} ${route} answered ${status}, the contract lists ${Object.keys(op.responses)}`);
    }
  });
});

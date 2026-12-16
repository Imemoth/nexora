// REST API v1, round 1: the permission boundary. Authentication (user JWT and Nexora token), scopes, account isolation,
// project allow-lists, rate limits, CORS preflight, routing, and log hygiene.
import { after, before, describe, test } from 'node:test';
import assert from 'node:assert/strict';
import { componentValidator, loadContract } from '../support/contract.ts';
import { buildWorld, ORIGIN_OK, type Res, type World } from '../support/world.ts';

const problem = componentValidator(loadContract(), 'Problem');
let w: World;
before(async () => { w = await buildWorld(); });
after(async () => { await w.close(); });

const ids = (r: Res) => (r.json.data as Array<{ id: string }>).map((x) => x.id);
const READS = (): string[] => ['/v1/projects', '/v1/tasks', `/v1/projects/${w.ids.pA1}`, `/v1/tasks/${w.ids.t1}`];

describe('authentication', () => {
  test('no credentials: 401 with a Bearer challenge on every read endpoint', async () => {
    for (const p of READS()) {
      const r = await w.get(p);
      assert.equal(r.status, 401, p);
      assert.equal(r.json.code, 'authentication_required');
      assert.equal(r.headers.get('www-authenticate'), 'Bearer realm="nexora"');
      assert.equal(problem(r.json), null);
    }
  });

  test('wrong schemes and malformed Authorization headers are 401', async () => {
    for (const auth of ['Basic dXNlcjpwYXNz', 'Bearer', 'Bearer ', `Bearer ${w.tokens.full} extra`, `Token ${w.tokens.full}`, w.tokens.full!, 'Bearer  ']) {
      const r = await w.get('/v1/tasks', { auth });
      assert.equal(r.status, 401, auth);
    }
  });

  test('the Bearer scheme name is case-insensitive', async () => {
    assert.equal((await w.get('/v1/tasks', { auth: `bearer ${w.tokens.full}` })).status, 200);
    assert.equal((await w.get('/v1/tasks', { auth: `BEARER ${w.tokens.full}` })).status, 200);
  });

  test('unknown, expired, revoked and anonymous-owner tokens are indistinguishable 401 invalid_token', async () => {
    const bodies = new Set<string>();
    for (const token of ['nxr_' + 'A'.repeat(43), w.tokens.expired!, w.tokens.revoked!, w.tokens.anonymousOwner!]) {
      const r = await w.get('/v1/tasks', { token });
      assert.equal(r.status, 401);
      assert.equal(r.json.code, 'invalid_token');
      assert.equal(r.headers.get('www-authenticate'), 'Bearer realm="nexora", error="invalid_token"');
      bodies.add(JSON.stringify({ ...r.json, request_id: undefined }));
    }
    assert.equal(bodies.size, 1, 'the four failures must not be distinguishable');
  });

  test('user JWT: valid for its own account; wrong secret, expired, anonymous and service_role are 401', async () => {
    assert.equal((await w.get('/v1/tasks', { jwt: w.jwts.a })).status, 200);
    for (const k of ['wrongSecret', 'expired', 'anonymous', 'serviceRole']) {
      const r = await w.get('/v1/tasks', { jwt: w.jwts[k]! });
      assert.equal(r.status, 401, k);
      assert.equal(r.json.code, 'invalid_token');
    }
  });

  test('a JWT carries every scope of its own account (a user session is the account itself)', async () => {
    for (const p of READS()) assert.equal((await w.get(p, { jwt: w.jwts.a })).status, 200, p);
  });

  test('without a configured JWT secret every JWT is refused (fail closed), Nexora tokens still work', async () => {
    const h = w.makeHandler({ config: { jwt: null } });
    const call = async (auth: string) => (await h(new Request('http://api.test/v1/tasks', { headers: { authorization: auth } }))).status;
    assert.equal(await call(`Bearer ${w.jwts.a}`), 401);
    assert.equal(await call(`Bearer ${w.tokens.full}`), 200);
  });

  test('a 401 never echoes the credential', async () => {
    const r = await w.get('/v1/tasks', { token: 'nxr_secret-value-that-must-not-leak' });
    assert.ok(!r.text.includes('secret-value'));
    assert.ok(!JSON.stringify([...r.headers]).includes('secret-value'));
  });
});

describe('scopes (a token only does what it was granted)', () => {
  test('tasks:read reads tasks only, projects:read reads projects only', async () => {
    assert.equal((await w.get('/v1/tasks', { token: w.tokens.tasksOnly })).status, 200);
    assert.equal((await w.get(`/v1/tasks/${w.ids.t1}`, { token: w.tokens.tasksOnly })).status, 200);
    for (const p of ['/v1/projects', `/v1/projects/${w.ids.pA1}`]) {
      const r = await w.get(p, { token: w.tokens.tasksOnly });
      assert.equal(r.status, 403, p);
      assert.equal(r.json.code, 'insufficient_scope');
      assert.ok(r.json.detail.includes('projects:read'));
      assert.equal(problem(r.json), null);
    }
    assert.equal((await w.get('/v1/projects', { token: w.tokens.projectsOnly })).status, 200);
    assert.equal((await w.get(`/v1/projects/${w.ids.pA1}`, { token: w.tokens.projectsOnly })).status, 200);
    for (const p of ['/v1/tasks', `/v1/tasks/${w.ids.t1}`]) assert.equal((await w.get(p, { token: w.tokens.projectsOnly })).status, 403, p);
  });

  test('write-only and delete-only tokens cannot read anything', async () => {
    for (const t of ['writeOnly', 'deleteOnly']) for (const p of READS()) assert.equal((await w.get(p, { token: w.tokens[t]! })).status, 403, `${t} ${p}`);
  });

  test('the scope check happens before any data is touched: a 403 is identical for existing and missing ids', async () => {
    const a = await w.get(`/v1/projects/${w.ids.pA1}`, { token: w.tokens.tasksOnly });
    const b = await w.get('/v1/projects/00000000-0000-4000-8000-000000000000', { token: w.tokens.tasksOnly });
    assert.deepEqual({ ...a.json, request_id: 0 }, { ...b.json, request_id: 0 });
  });

  test('HEAD obeys the same scopes and has no body', async () => {
    const h = await w.call('HEAD', '/v1/projects', { token: w.tokens.tasksOnly });
    assert.equal(h.status, 403);
    assert.equal(h.text, '');
  });
});

describe('account isolation', () => {
  test('account B sees only its own project and task, by token and by JWT', async () => {
    for (const opts of [{ token: w.tokens.otherAccount! }, { jwt: w.jwts.b! }]) {
      assert.deepEqual(ids(await w.get('/v1/projects', opts)), [w.ids.pB1]);
      assert.deepEqual(ids(await w.get('/v1/tasks', opts)), [w.ids.tB1]);
      assert.equal((await w.get(`/v1/tasks/${w.ids.tB1}`, opts)).json.notes, 'B-SECRET jegyzet');
    }
  });

  test("account B cannot read A's resources: detail is 404 (same as a missing id), lists and filters are empty", async () => {
    for (const opts of [{ token: w.tokens.otherAccount! }, { jwt: w.jwts.b! }]) {
      const strip = (r: Res) => ({ ...r.json, request_id: 0 });
      const missing = await w.get('/v1/tasks/00000000-0000-4000-8000-000000000000', opts);
      for (const p of [`/v1/projects/${w.ids.pA1}`, `/v1/tasks/${w.ids.t1}`, `/v1/tasks/${w.ids.t6}`, `/v1/projects/${w.ids.pA5}`]) {
        const r = await w.get(p, opts);
        assert.equal(r.status, 404, p);
        assert.deepEqual(strip(r), strip(missing));
      }
      assert.deepEqual(ids(await w.get(`/v1/tasks?project_id=${w.ids.pA1}`, opts)), []);
      assert.deepEqual(ids(await w.get(`/v1/tasks?parent_id=${w.ids.t1}`, opts)), []);
      assert.deepEqual(ids(await w.get('/v1/tasks?q=feladat&limit=100', opts)), [w.ids.tB1], 'a search that matches many of A\'s titles finds only B\'s own');
      const everything = (await w.get('/v1/tasks?limit=100', opts)).text + (await w.get('/v1/projects?limit=100', opts)).text;
      for (const key of ['pA1', 'pA2', 'pA3', 'pA5', 't1', 't2', 't3', 't6', 't7']) assert.ok(!everything.includes(w.ids[key]!), `${key} leaked`);
      assert.ok(!everything.includes('Első feladat') && !everything.includes('titkos jegyzet'));
    }
  });

  test("account A never receives B's data", async () => {
    const everything = (await w.get('/v1/tasks?limit=100&status=archived', { token: w.tokens.full })).text
      + (await w.get('/v1/tasks?limit=100', { token: w.tokens.full })).text + (await w.get('/v1/projects', { token: w.tokens.full })).text;
    assert.ok(!everything.includes('B-SECRET') && !everything.includes(w.ids.pB1!) && !everything.includes(w.ids.tB1!));
    assert.equal((await w.get(`/v1/projects/${w.ids.pB1}`, { token: w.tokens.full })).status, 404);
    assert.equal((await w.get(`/v1/tasks/${w.ids.tB1}`, { token: w.tokens.full })).status, 404);
  });

  test("a token of B whose allow-list names A's project still sees nothing of A (the allow-list can only narrow)", async () => {
    const t = w.tokens.foreignAllowlist!;
    assert.deepEqual(ids(await w.get('/v1/projects', { token: t })), []);
    assert.deepEqual(ids(await w.get('/v1/tasks', { token: t })), []);
    assert.equal((await w.get(`/v1/projects/${w.ids.pA1}`, { token: t })).status, 404);
    assert.equal((await w.get(`/v1/tasks/${w.ids.t1}`, { token: t })).status, 404);
  });
});

describe('project allow-list tokens', () => {
  const t = () => w.tokens.allowlist!;
  test('projects: only the allowed project is listed and readable', async () => {
    assert.deepEqual(ids(await w.get('/v1/projects', { token: t() })), [w.ids.pA1]);
    assert.equal((await w.get(`/v1/projects/${w.ids.pA1}`, { token: t() })).status, 200);
    for (const p of ['pA2', 'pA3', 'pA5']) assert.equal((await w.get(`/v1/projects/${w.ids[p]}`, { token: t() })).status, 404, p);
  });
  test('tasks: only tasks of the allowed project, detail of others is 404, filtering for a foreign project is empty', async () => {
    assert.deepEqual(ids(await w.get('/v1/tasks?limit=100', { token: t() })), [w.ids.t6, w.ids.t3, w.ids.t2, w.ids.t1]);
    assert.equal((await w.get(`/v1/tasks/${w.ids.t1}`, { token: t() })).status, 200);
    assert.equal((await w.get(`/v1/tasks/${w.ids.t7}`, { token: t() })).status, 404);
    assert.deepEqual(ids(await w.get(`/v1/tasks?project_id=${w.ids.pA2}`, { token: t() })), []);
    assert.deepEqual(ids(await w.get(`/v1/tasks?project_id=${w.ids.pA1}&status=done`, { token: t() })), [w.ids.t3]);
  });
  test('an allow-listed cursor cannot be used with the unrestricted token of the same account', async () => {
    const page = await w.get('/v1/tasks?limit=2', { token: t() });
    const r = await w.get(`/v1/tasks?limit=2&cursor=${encodeURIComponent(page.json.next_cursor)}`, { token: w.tokens.full });
    assert.equal(r.status, 400);
  });
});

describe('rate limits', () => {
  test('the 6th read of a client within the window is 429 with Retry-After; HEAD counts; other clients are unaffected; the window resets', async () => {
    const h = w.makeHandler({ config: { rate: { readPerClientPerMinute: 5, readPerOwnerPerMinute: 100, preflightPerAddressPerMinute: 100, authFailuresPerAddressPerMinute: 100, writePerClientPerMinute: 100_000, writePerOwnerPerMinute: 100_000 } } });
    const go = async (m: string, token: string) => h(new Request('http://api.test/v1/projects', { method: m, headers: { authorization: `Bearer ${token}` } }));
    for (let i = 0; i < 4; i++) assert.equal((await go('GET', w.tokens.full!)).status, 200);
    assert.equal((await go('HEAD', w.tokens.full!)).status, 200);
    const limited = await go('GET', w.tokens.full!);
    assert.equal(limited.status, 429);
    assert.match(limited.headers.get('retry-after') ?? '', /^[1-9][0-9]*$/);
    assert.equal(limited.headers.get('content-type'), 'application/problem+json');
    const body = await limited.json() as any;
    assert.equal(problem(body), null);
    assert.equal(body.code, 'rate_limited');
    assert.equal((await go('GET', w.tokens.tasksOnly!)).status, 403, 'another client is judged on its own (and its scope)');
    assert.equal((await go('GET', w.tokens.projectsOnly!)).status, 200, 'another client has its own window');
    w.clock.now += 60_000;
    assert.equal((await go('GET', w.tokens.full!)).status, 200, 'a new window starts after a minute');
  });

  test('clients of one account also share an owner-wide cap', async () => {
    const h = w.makeHandler({ config: { rate: { readPerClientPerMinute: 3, readPerOwnerPerMinute: 4, preflightPerAddressPerMinute: 100, authFailuresPerAddressPerMinute: 100, writePerClientPerMinute: 100_000, writePerOwnerPerMinute: 100_000 } } });
    const go = async (token: string) => (await h(new Request('http://api.test/v1/projects', { headers: { authorization: `Bearer ${token}` } }))).status;
    assert.deepEqual([await go(w.tokens.full!), await go(w.tokens.full!), await go(w.tokens.full!)], [200, 200, 200]);
    assert.equal(await go(w.tokens.projectsOnly!), 200);
    assert.equal(await go(w.tokens.projectsOnly!), 429, 'the account is at its overall cap although this client used 1 of 3');
    assert.equal(await go(w.tokens.otherAccount!), 200, 'another account is unaffected');
  });

  test('repeated failed authentication from one address turns 401 into 429, valid callers and other addresses are unaffected', async () => {
    const h = w.makeHandler({ config: { rate: { readPerClientPerMinute: 100, readPerOwnerPerMinute: 100, preflightPerAddressPerMinute: 100, authFailuresPerAddressPerMinute: 3, writePerClientPerMinute: 100_000, writePerOwnerPerMinute: 100_000 } } });
    const go = async (token: string, remote: string) => (await h(new Request('http://api.test/v1/tasks', { headers: { authorization: `Bearer ${token}` } }), { remoteAddress: remote }));
    for (let i = 0; i < 3; i++) assert.equal((await go('nxr_bad', '10.0.0.1')).status, 401);
    const blocked = await go('nxr_bad', '10.0.0.1');
    assert.equal(blocked.status, 429);
    assert.match(blocked.headers.get('retry-after') ?? '', /^[1-9][0-9]*$/);
    assert.equal((await go(w.tokens.full!, '10.0.0.1')).status, 200, 'a valid token from the same address still works');
    assert.equal((await go('nxr_bad', '10.0.0.2')).status, 401, 'another address has its own failure budget');
  });
});

describe('OPTIONS, CORS and routing', () => {
  const allowFor = (p: string): string => (/\/v1\/(projects|tasks)$/.test(p) ? 'GET, HEAD, POST, OPTIONS' : 'GET, HEAD, PUT, PATCH, DELETE, OPTIONS');
  test('OPTIONS needs no credentials and answers 204 with the exact Allow list and no body', async () => {
    for (const p of READS()) {
      const r = await w.call('OPTIONS', p);
      assert.equal(r.status, 204, p);
      assert.equal(r.headers.get('allow'), allowFor(p));
      assert.equal(r.text, '');
      assert.equal(r.headers.get('cache-control'), 'no-store');
      assert.match(r.headers.get('x-request-id') ?? '', /^[0-9a-f-]{36}$/);
      assert.equal(r.headers.get('access-control-allow-origin'), null, 'no CORS headers without an Origin');
    }
  });

  test('an approved origin gets a precise preflight answer: no wildcard, no credentials', async () => {
    const r = await w.call('OPTIONS', '/v1/tasks', { headers: { origin: ORIGIN_OK, 'access-control-request-method': 'GET', 'access-control-request-headers': 'authorization' } });
    assert.equal(r.status, 204);
    assert.equal(r.headers.get('access-control-allow-origin'), ORIGIN_OK);
    assert.match(r.headers.get('vary') ?? '', /Origin/);
    assert.equal(r.headers.get('access-control-allow-methods'), allowFor('/v1/tasks'));
    const hdrs = (r.headers.get('access-control-allow-headers') ?? '').split(',').map((x) => x.trim().toLowerCase()).sort();
    assert.deepEqual(hdrs, ['authorization', 'content-type', 'idempotency-key', 'if-match']);
    const exposed = (r.headers.get('access-control-expose-headers') ?? '').split(',').map((x) => x.trim().toLowerCase()).sort();
    assert.deepEqual(exposed, ['etag', 'idempotency-replayed', 'location', 'retry-after', 'x-request-id']);
    assert.equal(r.headers.get('access-control-allow-credentials'), null);
    assert.notEqual(r.headers.get('access-control-allow-origin'), '*');
  });

  test('an origin that is not approved is refused (403, no body), including "null" and look-alikes', async () => {
    for (const origin of ['http://evil.example', 'null', `${ORIGIN_OK}.evil.example`, 'http://localhost:5174', 'HTTP://LOCALHOST:5173']) {
      const r = await w.call('OPTIONS', '/v1/tasks', { headers: { origin } });
      assert.equal(r.status, 403, origin);
      assert.equal(r.text, '');
      assert.equal(r.headers.get('access-control-allow-origin'), null);
      assert.match(r.headers.get('x-request-id') ?? '', /^[0-9a-f-]{36}$/);
    }
  });

  test('simple reads from an approved origin carry the CORS headers; from others they do not', async () => {
    const ok = await w.get('/v1/projects', { token: w.tokens.full, headers: { origin: ORIGIN_OK } });
    assert.equal(ok.headers.get('access-control-allow-origin'), ORIGIN_OK);
    assert.match(ok.headers.get('access-control-expose-headers') ?? '', /ETag/i);
    assert.match(ok.headers.get('vary') ?? '', /Origin/);
    const other = await w.get('/v1/projects', { token: w.tokens.full, headers: { origin: 'http://evil.example' } });
    assert.equal(other.status, 200);
    assert.equal(other.headers.get('access-control-allow-origin'), null);
  });

  test('preflight is rate limited per address with a body-less 429', async () => {
    const h = w.makeHandler({ config: { rate: { readPerClientPerMinute: 100, readPerOwnerPerMinute: 100, preflightPerAddressPerMinute: 3, authFailuresPerAddressPerMinute: 100, writePerClientPerMinute: 100_000, writePerOwnerPerMinute: 100_000 } } });
    const go = () => h(new Request('http://api.test/v1/tasks', { method: 'OPTIONS' }), { remoteAddress: '10.9.9.9' });
    for (let i = 0; i < 3; i++) assert.equal((await go()).status, 204);
    const r = await go();
    assert.equal(r.status, 429);
    assert.match(r.headers.get('retry-after') ?? '', /^[1-9][0-9]*$/);
    assert.equal(await r.text(), '');
  });

  test('methods a route does not offer are 405 with that route\'s own Allow; unknown routes are 404', async () => {
    for (const [m, p] of [['PATCH', '/v1/tasks'], ['PUT', '/v1/projects'], ['DELETE', '/v1/tasks'], ['POST', `/v1/tasks/${w.ids.t1}`], ['POST', `/v1/projects/${w.ids.pA1}`], ['PURGE', '/v1/tasks']] as const) {
      const r = await w.call(m, p, { token: w.tokens.full });
      assert.equal(r.status, 405, `${m} ${p}`);
      assert.equal(r.headers.get('allow'), allowFor(p), `${m} ${p}`);
      assert.equal(problem(r.json), null);
    }
    for (const p of ['/', '/v1', '/v1/', '/v1/tasks/', '/v1/nope', '/v2/tasks', '/v1/tasks/x/y', '/v1/projects/' + w.ids.pA1 + '/tasks']) {
      const r = await w.get(p, { token: w.tokens.full });
      assert.equal(r.status, 404, p);
      assert.equal(problem(r.json), null);
    }
  });

  test('a GET or HEAD that carries a body is refused', async () => {
    const r = await w.get('/v1/tasks', { token: w.tokens.full, headers: { 'content-length': '5' } });
    assert.equal(r.status, 400);
    assert.equal(r.json.code, 'invalid_request');
    const ok = await w.get('/v1/tasks', { token: w.tokens.full, headers: { 'content-length': '0' } });
    assert.equal(ok.status, 200, 'an explicit zero length is fine (Postman sends it)');
  });
});

describe('logs carry no secrets, bodies or personal data', () => {
  test('only request id, operation, route template, status, timing and pseudonyms are logged', async () => {
    w.logs.length = 0;
    await w.get(`/v1/tasks/${w.ids.t1}`, { token: w.tokens.full });
    await w.get(`/v1/tasks/${w.ids.t1}`, { token: w.tokens.full });
    await w.get('/v1/tasks?q=ELS%C5%90&limit=2', { token: w.tokens.projectsOnly });
    await w.get('/v1/tasks?cursor=SECRETCURSORVALUE.abc', { jwt: w.jwts.a });
    await w.get('/v1/projects', { token: 'nxr_leaked-looking-token' });
    await w.call('HEAD', '/v1/projects', { token: w.tokens.otherAccount });
    const dump = JSON.stringify(w.logs);
    assert.equal(w.logs.length, 6);
    for (const secret of [...Object.values(w.tokens), ...Object.values(w.jwts), 'Bearer', 'SECRETCURSORVALUE', 'ELS', 'titkos jegyzet', 'Első feladat', 'leaked-looking', w.ids.a!, w.ids.b!]) {
      assert.ok(!dump.includes(secret!), `log contains ${secret!.slice(0, 12)}…`);
    }
    const [e1, e2, e3, e4, e5, e6] = w.logs as [any, any, any, any, any, any];
    assert.equal(e1.route, '/v1/tasks/{task_id}');
    assert.equal(e1.method, 'GET');
    assert.equal(e1.status, 200);
    assert.equal(e1.resource_id, w.ids.t1);
    assert.equal(typeof e1.duration_ms, 'number');
    assert.match(e1.request_id, /^[0-9a-f-]{36}$/);
    assert.match(e1.client, /^[0-9a-f]{12}$/);
    assert.equal(e1.client, e2.client, 'the same client has a stable pseudonym');
    assert.notEqual(e1.client, e3.client, 'different clients have different pseudonyms');
    assert.equal(e3.status, 403);
    assert.equal(e3.error_code, 'insufficient_scope');
    assert.equal(e4.status, 400);
    assert.equal(e4.error_code, 'invalid_cursor');
    assert.equal(e5.status, 401);
    assert.equal(e5.client, undefined, 'no identity is attributed to a failed authentication');
    assert.equal(e6.method, 'HEAD');
    assert.equal(e6.route, '/v1/projects');
  });
});

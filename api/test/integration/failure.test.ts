// REST API v1, round 1: the database boundary and failure behaviour. The runtime role can only read as the claimed owner,
// inside a read-only transaction, with a statement timeout; failures never leak details and never look like success.
import { after, before, describe, test } from 'node:test';
import assert from 'node:assert/strict';
import { createPgDb, type Db } from '../../src/db.ts';
import { hashToken } from '../../src/token.ts';
import { buildWorld, type World } from '../support/world.ts';
import { generateToken } from '../../src/token.ts';

let w: World;
before(async () => { w = await buildWorld(); });
after(async () => { await w.close(); });

const rejectsWith = async (p: Promise<unknown>, code: string) =>
  assert.rejects(p, (e: Error & { code?: string }) => e.code === code, `expected SQLSTATE ${code}`);

describe('the database session of one request', () => {
  const db = () => createPgDb(w.db.api, 5000);

  test('RLS alone limits reads to the claimed owner (even a query without an owner predicate)', async () => {
    const mine = await db().readAs(w.ids.a!, async (s) => s.query<{ id: string }>('select id from public.projects order by id'));
    assert.deepEqual(mine.map((r) => r.id).sort(), [w.ids.pA1, w.ids.pA2, w.ids.pA3, w.ids.pA4, w.ids.pA5].sort());
    const theirs = await db().readAs(w.ids.b!, async (s) => s.query<{ id: string }>('select id from public.tasks'));
    assert.deepEqual(theirs.map((r) => r.id), [w.ids.tB1]);
  });

  test('an unknown owner sees nothing', async () => {
    const rows = await db().readAs('00000000-0000-4000-8000-000000000000', async (s) => s.query('select id from public.projects'));
    assert.deepEqual(rows, []);
  });

  test('the transaction is read-only: no write succeeds, not even for the owner', async () => {
    await rejectsWith(db().readAs(w.ids.a!, async (s) => s.query(`update public.tasks set title = 'x' where id = $1`, [w.ids.t1])), '25006');
    await rejectsWith(db().readAs(w.ids.a!, async (s) => s.query(`insert into public.projects (owner_id, name) values ($1, 'x')`, [w.ids.a])), '25006');
    const title = await w.db.admin.query('select title from public.tasks where id = $1', [w.ids.t1]);
    assert.equal(title.rows[0].title, 'Első feladat');
  });

  test('the session cannot escalate: service_role, postgres and the token table are out of reach', async () => {
    await rejectsWith(db().readAs(w.ids.a!, async (s) => s.query('set local role service_role')), '42501');
    await rejectsWith(db().readAs(w.ids.a!, async (s) => s.query('set local role postgres')), '42501');
    await rejectsWith(db().readAs(w.ids.a!, async (s) => s.query('select 1 from nexora_rest.tokens')), '42501');
    await rejectsWith(db().readAs(w.ids.a!, async (s) => s.query('select * from auth.users')), '42501');
  });

  test('the claims cannot be forged from inside: a second owner id in a query does not change who the session is', async () => {
    const rows = await db().readAs(w.ids.a!, async (s) => s.query<{ id: string }>(
      `select id from public.projects where owner_id = $1`, [w.ids.b]));
    assert.deepEqual(rows, [], "asking for B's rows as A returns nothing");
  });

  test('a slow statement is cancelled by the statement timeout (SQLSTATE 57014)', async () => {
    await rejectsWith(createPgDb(w.db.api, 50).readAs(w.ids.a!, async (s) => s.query('select pg_sleep(2)')), '57014');
  });

  test('one request never sees another request\'s identity (connections are reused safely)', async () => {
    const single = createPgDb(new (await import('pg')).default.Pool({ database: w.db.name, user: 'nexora_api', password: 'test-only-password-not-a-secret', max: 1 }), 5000);
    const a = await single.readAs(w.ids.a!, async (s) => s.query<{ n: string }>('select count(*)::text n from public.projects'));
    const b = await single.readAs(w.ids.b!, async (s) => s.query<{ n: string }>('select count(*)::text n from public.projects'));
    const none = await single.readAs('00000000-0000-4000-8000-000000000000', async (s) => s.query<{ n: string }>('select count(*)::text n from public.projects'));
    assert.deepEqual([a[0]!.n, b[0]!.n, none[0]!.n], ['5', '1', '0']);
  });
});

describe('token lookup', () => {
  test('returns the grant for a live token and nothing for expired, revoked, anonymous-owner or unknown ones', async () => {
    const db = createPgDb(w.db.api, 5000);
    const live = await db.lookupToken(hashToken(w.tokens.allowlist!));
    assert.ok(live);
    assert.equal(live.ownerId, w.ids.a);
    assert.deepEqual(live.scopes.sort(), ['projects:read', 'tasks:read']);
    assert.deepEqual(live.projectIds, [w.ids.pA1]);
    assert.equal((await db.lookupToken(hashToken(w.tokens.full!)))!.projectIds, null);
    for (const k of ['expired', 'revoked', 'anonymousOwner']) assert.equal(await db.lookupToken(hashToken(w.tokens[k]!)), null, k);
    assert.equal(await db.lookupToken(generateToken().hash), null);
  });
});

describe('failures are reported honestly and without details', () => {
  const stub = (over: Partial<Db>): Db => ({ lookupToken: async () => null, readAs: async () => { throw new Error('unused'); }, writeAs: async () => { throw new Error('unused'); }, ...over });
  const grant = { tokenId: 't', clientId: 'c', ownerId: '8d273b21-cf69-4f3e-b976-e68618c3615c', scopes: ['tasks:read', 'projects:read'], projectIds: null };

  test('a query cancelled by the timeout is 503 with Retry-After, not an empty success', async () => {
    const h = w.makeHandler({ db: stub({ lookupToken: async () => grant, readAs: async () => { throw Object.assign(new Error('canceling statement due to statement timeout'), { code: '57014' }); } }) });
    const r = await h(new Request('http://api.test/v1/tasks', { headers: { authorization: 'Bearer nxr_x' } }));
    assert.equal(r.status, 503);
    assert.match(r.headers.get('retry-after') ?? '', /^[1-9][0-9]*$/);
    const body = await r.json() as any;
    assert.equal(body.code, 'service_unavailable');
    assert.ok(!JSON.stringify(body).includes('statement timeout'));
  });

  test('connection failures (refused, too many clients, shutdown) are 503; the token lookup failing is 503 too', async () => {
    for (const code of ['ECONNREFUSED', '53300', '57P01', '08006', 'ETIMEDOUT']) {
      const err = Object.assign(new Error(`down ${code}`), { code });
      const h1 = w.makeHandler({ db: stub({ lookupToken: async () => grant, readAs: async () => { throw err; } }) });
      assert.equal((await h1(new Request('http://api.test/v1/projects', { headers: { authorization: 'Bearer nxr_x' } }))).status, 503, code);
      const h2 = w.makeHandler({ db: stub({ lookupToken: async () => { throw err; } }) });
      assert.equal((await h2(new Request('http://api.test/v1/projects', { headers: { authorization: 'Bearer nxr_x' } }))).status, 503, `lookup ${code}`);
    }
  });

  test('an unexpected error is a 500 with a request id and no detail, in the response and in the logs', async () => {
    w.logs.length = 0;
    const h = w.makeHandler({ db: stub({ lookupToken: async () => grant, readAs: async () => { throw new Error('boom: select password from secrets'); } }) });
    const r = await h(new Request('http://api.test/v1/projects', { headers: { authorization: 'Bearer nxr_x' } }));
    assert.equal(r.status, 500);
    const text = await r.text();
    const body = JSON.parse(text);
    assert.equal(body.code, 'internal_error');
    assert.equal(body.request_id, r.headers.get('x-request-id'));
    assert.ok(!text.includes('boom') && !text.includes('password'));
    assert.ok(!JSON.stringify(w.logs).includes('boom'), 'error messages are not logged');
    assert.equal(w.logs.at(-1)!.error_code, 'internal_error');
  });

  test('a HEAD failure is the same status without a body', async () => {
    const h = w.makeHandler({ db: stub({ lookupToken: async () => grant, readAs: async () => { throw new Error('x'); } }) });
    const r = await h(new Request('http://api.test/v1/projects', { method: 'HEAD', headers: { authorization: 'Bearer nxr_x' } }));
    assert.equal(r.status, 500);
    assert.equal(await r.text(), '');
  });

  test('an expired or revoked token is refused again on every request (permission is re-checked, never cached)', async () => {
    const { token, tokenId } = await (await import('../support/seed.ts')).mintToken(w.db.admin, w.ids.a!, { scopes: ['projects:read'] });
    assert.equal((await w.get('/v1/projects', { token })).status, 200);
    await w.db.admin.query('update nexora_rest.tokens set revoked_at = now() where id = $1', [tokenId]);
    assert.equal((await w.get('/v1/projects', { token })).status, 401, 'revoked between two requests');
  });

  test('a token revoked between two pages stops the listing at the next page', async () => {
    const { token, tokenId } = await (await import('../support/seed.ts')).mintToken(w.db.admin, w.ids.a!, { scopes: ['projects:read'] });
    const first = await w.get('/v1/projects?limit=2', { token });
    assert.equal(first.status, 200);
    await w.db.admin.query('update nexora_rest.tokens set revoked_at = now() where id = $1', [tokenId]);
    const second = await w.get(`/v1/projects?limit=2&cursor=${encodeURIComponent(first.json.next_cursor)}`, { token });
    assert.equal(second.status, 401);
  });
});

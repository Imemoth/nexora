// The synthetic test world: two accounts, their projects and tasks (including a tombstone, an archived task, a subtask and
// 30 rows sharing one created_at), a set of tokens with different scopes, and a handler wired to the disposable database.
import type pg from 'pg';
import type { ApiConfig } from '../../src/config.ts';
import { createPgDb, type Db } from '../../src/db.ts';
import { createHandler, type LogEntry } from '../../src/handler.ts';
import { createTestDatabase, type TestDatabase } from './pg.ts';
import { mintToken, seedProject, seedTask, seedUser } from './seed.ts';
import { signJwt, TEST_JWT_ISSUER, TEST_JWT_SECRET } from './jwt.ts';

export const ORIGIN_OK = 'http://localhost:5173';

export function testConfig(over: Partial<ApiConfig> = {}): ApiConfig {
  return {
    jwt: { secret: TEST_JWT_SECRET, issuer: TEST_JWT_ISSUER },
    cursorSecret: 'integration-cursor-secret-0123456789abcdef',
    logSecret: 'integration-log-secret-0123456789abcdefghij',
    allowedOrigins: [ORIGIN_OK],
    // The shared world's clock is frozen, so a window never rolls over: generous limits here, the dedicated rate tests set their own.
    rate: { readPerClientPerMinute: 100_000, readPerOwnerPerMinute: 100_000, preflightPerAddressPerMinute: 100_000, authFailuresPerAddressPerMinute: 100_000, writePerClientPerMinute: 100_000, writePerOwnerPerMinute: 100_000 },
    statementTimeoutMs: 5000,
    ...over,
  };
}

export interface Res { status: number; headers: Headers; text: string; json: any }
export interface CallOpts {
  token?: string; jwt?: string; auth?: string; headers?: Record<string, string>; remote?: string;
  /** An object is sent as JSON (Content-Type: application/json unless overridden); a string is sent verbatim. */
  body?: unknown;
}

export interface World {
  db: TestDatabase;
  clock: { now: number };
  logs: LogEntry[];
  observed: Array<{ method: string; route: string; status: number }>;
  ids: Record<string, string>;
  tokens: Record<string, string>;
  jwts: Record<string, string>;
  call(method: string, path: string, opts?: CallOpts): Promise<Res>;
  get(path: string, opts?: CallOpts): Promise<Res>;
  makeHandler(over?: { config?: Partial<ApiConfig>; db?: Db }): (req: Request, ctx?: { remoteAddress?: string }) => Promise<Response>;
  close(): Promise<void>;
}

const routeOf = (path: string) => path.split('?')[0]!.replace(/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/g, '{id}');

export async function buildWorld(opts: { config?: Partial<ApiConfig> } = {}): Promise<World> {
  const db = await createTestDatabase();
  const a = await seedUser(db.admin);
  const b = await seedUser(db.admin);
  const anon = await seedUser(db.admin, { anonymous: true });
  const ids: Record<string, string> = { a, b, anon };

  // projects of A (separate statements: distinct created_at, oldest first)
  ids.pA1 = await seedProject(db.admin, a, 'Próbaprojekt', { sortOrder: 0 });
  ids.pA2 = await seedProject(db.admin, a, 'Második projekt', { sortOrder: 1 });
  ids.pA3 = await seedProject(db.admin, a, 'Árvíztűrő tükörfúrógép', { sortOrder: 2 });
  ids.pA4 = await seedProject(db.admin, a, 'Törölt projekt', { deleted: true });
  ids.pA5 = await seedProject(db.admin, a, 'Archivált projekt', { archived: true, sortOrder: 3 });
  ids.pB1 = await seedProject(db.admin, b, 'B titkos projekt');

  // tasks of A in pA1
  ids.t1 = await seedTask(db.admin, a, ids.pA1!, { title: 'Első feladat', status: 'open', priority: 'high', dueDate: '2027-01-15', dueTime: '09:00', notes: 'titkos jegyzet', sortOrder: 2 });
  ids.t2 = await seedTask(db.admin, a, ids.pA1!, { title: 'Második feladat', status: 'in_progress', priority: 'medium', dueDate: '2027-01-20' });
  ids.t3 = await seedTask(db.admin, a, ids.pA1!, { title: 'Harmadik 50%_kedvezmény', status: 'done', priority: 'low', completedAt: '2026-12-01T10:00:00Z' });
  ids.t4 = await seedTask(db.admin, a, ids.pA1!, { title: 'Archivált feladat', status: 'archived' });
  ids.t5 = await seedTask(db.admin, a, ids.pA1!, { title: 'Törölt feladat', deleted: true });
  ids.t6 = await seedTask(db.admin, a, ids.pA1!, { title: 'Alfeladat', parent: ids.t1!, status: 'review' });
  ids.t7 = await seedTask(db.admin, a, ids.pA2!, { title: 'Másik projekt feladata', dueDate: '2027-02-01' });
  ids.tB1 = await seedTask(db.admin, b, ids.pB1!, { title: 'B-SECRET feladat', notes: 'B-SECRET jegyzet' });

  // 30 tasks inserted in ONE transaction: identical created_at, so the id tie-break of the keyset cursor is exercised
  const bulk: string[] = [];
  const c = await db.admin.connect();
  try {
    await c.query('begin');
    for (let i = 1; i <= 30; i++) bulk.push(await seedTask(c, a, ids.pA2!, { title: `Tömeges ${String(i).padStart(2, '0')}`, priority: 'low' }));
    await c.query('commit');
  } finally { c.release(); }
  ids.bulk = bulk.join(',');

  const tokens: Record<string, string> = {};
  tokens.full = (await mintToken(db.admin, a, { scopes: ['projects:read', 'tasks:read'], name: 'full read' })).token;
  tokens.tasksOnly = (await mintToken(db.admin, a, { scopes: ['tasks:read'] })).token;
  tokens.projectsOnly = (await mintToken(db.admin, a, { scopes: ['projects:read'] })).token;
  tokens.writeOnly = (await mintToken(db.admin, a, { scopes: ['tasks:write', 'projects:write'] })).token;
  tokens.deleteOnly = (await mintToken(db.admin, a, { scopes: ['tasks:delete', 'projects:delete'] })).token;
  tokens.allowlist = (await mintToken(db.admin, a, { scopes: ['projects:read', 'tasks:read'], projectIds: [ids.pA1!] })).token;
  tokens.rw = (await mintToken(db.admin, a, { scopes: ['projects:read', 'projects:write', 'tasks:read', 'tasks:write'], name: 'read+write' })).token;
  tokens.all = (await mintToken(db.admin, a, { scopes: ['projects:read', 'projects:write', 'projects:delete', 'tasks:read', 'tasks:write', 'tasks:delete'], name: 'everything' })).token;
  tokens.rwAllow = (await mintToken(db.admin, a, { scopes: ['projects:read', 'tasks:read', 'tasks:write', 'tasks:delete'], projectIds: [ids.pA1!] })).token;
  tokens.allB = (await mintToken(db.admin, b, { scopes: ['projects:read', 'projects:write', 'projects:delete', 'tasks:read', 'tasks:write', 'tasks:delete'] })).token;
  tokens.expired = (await mintToken(db.admin, a, { scopes: ['projects:read', 'tasks:read'], expiresInSeconds: -5 })).token;
  const revoked = await mintToken(db.admin, a, { scopes: ['projects:read', 'tasks:read'] });
  await db.admin.query('update nexora_rest.tokens set revoked_at = now() where id = $1', [revoked.tokenId]);
  tokens.revoked = revoked.token;
  tokens.otherAccount = (await mintToken(db.admin, b, { scopes: ['projects:read', 'tasks:read'] })).token;
  tokens.anonymousOwner = (await mintToken(db.admin, anon, { scopes: ['projects:read', 'tasks:read'] })).token;
  tokens.foreignAllowlist = (await mintToken(db.admin, b, { scopes: ['projects:read', 'tasks:read'], projectIds: [ids.pA1!] })).token; // allow-list names A's project

  const clock = { now: Date.now() };
  const jwts: Record<string, string> = {
    a: signJwt({ sub: a }, { nowMs: clock.now }),
    b: signJwt({ sub: b }, { nowMs: clock.now }),
    anonymous: signJwt({ sub: anon, is_anonymous: true }, { nowMs: clock.now }),
    wrongSecret: signJwt({ sub: a }, { nowMs: clock.now, secret: 'some-other-secret-0123456789abcdefghijklmn' }),
    expired: signJwt({ sub: a, exp: Math.floor(clock.now / 1000) - 60 }, { nowMs: clock.now }),
    serviceRole: signJwt({ sub: a, role: 'service_role' }, { nowMs: clock.now }),
  };

  const logs: LogEntry[] = [];
  const observed: World['observed'] = [];
  const pgDb = createPgDb(db.api, 5000);
  const makeHandler: World['makeHandler'] = (over = {}) =>
    createHandler({ db: over.db ?? pgDb, config: testConfig({ ...opts.config, ...over.config }), now: () => clock.now, log: (e) => logs.push(e) });
  const handler = makeHandler();

  const call: World['call'] = async (method, path, o = {}) => {
    const headers: Record<string, string> = { ...(o.headers ?? {}) };
    const bearer = o.auth ?? (o.token ? `Bearer ${o.token}` : o.jwt ? `Bearer ${o.jwt}` : undefined);
    if (bearer !== undefined) headers.authorization = bearer;
    let payload: string | undefined;
    if (o.body !== undefined) {
      payload = typeof o.body === 'string' ? o.body : JSON.stringify(o.body);
      if (!Object.keys(headers).some((k) => k.toLowerCase() === 'content-type') && typeof o.body !== 'string') headers['content-type'] = 'application/json';
    }
    const res = await handler(new Request(`http://api.test${path}`, { method, headers, body: payload }), { remoteAddress: o.remote ?? '127.0.0.1' });
    const text = await res.text();
    let json: any = null;
    try { json = text ? JSON.parse(text) : null; } catch { json = null; }
    observed.push({ method, route: routeOf(path), status: res.status });
    return { status: res.status, headers: res.headers, text, json };
  };

  return {
    db, clock, logs, observed, ids, tokens, jwts, call, get: (p, o) => call('GET', p, o), makeHandler,
    async close() { await db.close(); },
  };
}

export type { pg };

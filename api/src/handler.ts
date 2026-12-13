// The HTTP surface of REST API v1, round 1: GET / HEAD / OPTIONS on projects and tasks. Framework-free: a function from a
// Fetch API Request to a Response, so tests (and any host: Node, a worker) drive exactly the code that production runs.
// Order of checks: route -> method -> body-less -> authentication -> rate limit -> scope -> input validation -> data.
import { createHmac, randomUUID } from 'node:crypto';
import type { ApiConfig } from './config.ts';
import { createCursorCodec, type CursorContext } from './cursor.ts';
import { DbUnavailableError, type Db } from './db.ts';
import { InvalidTokenError, verifyJwt } from './jwt.ts';
import { FixedWindowLimiter } from './limiter.ts';
import { parseId, parseNoQuery, parseProjectListQuery, parseTaskListQuery, UUID_V4 } from './params.ts';
import { ApiError, problemBody, problems } from './problem.ts';
import { getProject, getTask, listProjects, listTasks } from './queries.ts';
import { hashToken, looksLikeNexoraToken } from './token.ts';

export interface LogEntry {
  request_id: string; method: string; route: string; status: number; duration_ms: number;
  client?: string; owner?: string; resource_id?: string; error_code?: string; error_class?: string; sqlstate?: string;
}
export interface HandlerDeps { db: Db; config: ApiConfig; now: () => number; log: (e: LogEntry) => void }
export type ApiHandler = (req: Request, ctx?: { remoteAddress?: string }) => Promise<Response>;

const ALLOW = 'GET, HEAD, OPTIONS';
const CORS_ALLOW_HEADERS = 'Authorization, Content-Type, Idempotency-Key, If-Match';
const CORS_EXPOSE_HEADERS = 'ETag, Idempotency-Replayed, Location, Retry-After, X-Request-ID';
const UNAVAILABLE_CODES = new Set(['ECONNREFUSED', 'ECONNRESET', 'ETIMEDOUT', 'EPIPE', 'ENOTFOUND']);

type Route =
  | { name: 'projects'; template: '/v1/projects'; scope: 'projects:read' }
  | { name: 'project'; template: '/v1/projects/{project_id}'; scope: 'projects:read'; rawId: string }
  | { name: 'tasks'; template: '/v1/tasks'; scope: 'tasks:read' }
  | { name: 'task'; template: '/v1/tasks/{task_id}'; scope: 'tasks:read'; rawId: string };

function matchRoute(path: string): Route | null {
  if (path === '/v1/projects') return { name: 'projects', template: '/v1/projects', scope: 'projects:read' };
  if (path === '/v1/tasks') return { name: 'tasks', template: '/v1/tasks', scope: 'tasks:read' };
  const m = /^\/v1\/(projects|tasks)\/([^/]+)$/.exec(path);
  if (!m) return null;
  return m[1] === 'projects'
    ? { name: 'project', template: '/v1/projects/{project_id}', scope: 'projects:read', rawId: m[2]! }
    : { name: 'task', template: '/v1/tasks/{task_id}', scope: 'tasks:read', rawId: m[2]! };
}

interface Principal { ownerId: string; clientId: string; scopes: ReadonlySet<string>; allow: string[] | null }
const ALL_SCOPES: ReadonlySet<string> = new Set(['projects:read', 'projects:write', 'projects:delete', 'tasks:read', 'tasks:write', 'tasks:delete']);

export function createHandler(deps: HandlerDeps): ApiHandler {
  const { db, config, now, log } = deps;
  const cursors = createCursorCodec(config.cursorSecret, now);
  const clientLimiter = new FixedWindowLimiter(config.rate.readPerClientPerMinute, 60_000, now);
  const ownerLimiter = new FixedWindowLimiter(config.rate.readPerOwnerPerMinute, 60_000, now);
  const preflightLimiter = new FixedWindowLimiter(config.rate.preflightPerAddressPerMinute, 60_000, now);
  const failureLimiter = new FixedWindowLimiter(config.rate.authFailuresPerAddressPerMinute, 60_000, now);
  const pseudonym = (kind: string, value: string) => createHmac('sha256', config.logSecret).update(`${kind}:${value}`).digest('hex').slice(0, 12);

  async function authenticate(req: Request, address: string): Promise<Principal> {
    const header = req.headers.get('authorization');
    if (header === null || header === '') throw problems.authenticationRequired();
    const fail = (): never => {
      const gate = failureLimiter.hit(address);
      throw gate.allowed ? problems.invalidToken() : problems.rateLimited(gate.retryAfterSeconds);
    };
    const m = /^bearer ([^\s]{1,2048})$/i.exec(header);
    if (!m) return fail();
    const bearer = m[1]!;
    if (looksLikeNexoraToken(bearer)) {
      const grant = await db.lookupToken(hashToken(bearer));
      if (!grant) return fail();
      return { ownerId: grant.ownerId, clientId: grant.clientId, scopes: new Set(grant.scopes), allow: grant.projectIds };
    }
    if (!config.jwt) return fail();
    try {
      const { sub } = verifyJwt(bearer, { secret: config.jwt.secret, issuer: config.jwt.issuer, now });
      return { ownerId: sub, clientId: `jwt:${sub}`, scopes: ALL_SCOPES, allow: null };
    } catch (e) {
      if (e instanceof InvalidTokenError) return fail();
      throw e;
    }
  }

  const subjectOf = (p: Principal) => `${p.ownerId}|${p.clientId}|${p.allow ? [...p.allow].sort().join(',') : '*'}`;

  async function dispatch(route: Route, p: Principal, url: URL): Promise<{ status: number; body: unknown; etag?: string; resourceId?: string }> {
    const sp = url.searchParams;
    switch (route.name) {
      case 'projects': {
        const q = parseProjectListQuery(sp);
        const ctx: CursorContext = { route: 'projects', subject: subjectOf(p), filters: JSON.stringify({ q: q.q }) };
        const after = q.cursor === null ? null : cursors.decode(q.cursor, ctx);
        const r = await db.readAs(p.ownerId, (s) => listProjects(s, p.ownerId, p.allow, q, after));
        return { status: 200, body: { data: r.items, next_cursor: r.next ? cursors.encode(ctx, r.next) : null } };
      }
      case 'tasks': {
        const q = parseTaskListQuery(sp);
        const ctx: CursorContext = {
          route: 'tasks', subject: subjectOf(p),
          filters: JSON.stringify({ q: q.q, p: q.projectId, a: q.parentId, s: q.status, r: q.priority, f: q.dueFrom, t: q.dueTo }),
        };
        const after = q.cursor === null ? null : cursors.decode(q.cursor, ctx);
        const r = await db.readAs(p.ownerId, (s) => listTasks(s, p.ownerId, p.allow, q, after));
        return { status: 200, body: { data: r.items, next_cursor: r.next ? cursors.encode(ctx, r.next) : null } };
      }
      case 'project': {
        const id = parseId(route.rawId);
        parseNoQuery(sp);
        const r = await db.readAs(p.ownerId, (s) => getProject(s, p.ownerId, p.allow, id));
        if (!r) throw problems.notFound();
        return { status: 200, body: r, etag: `"project-v1-${r.version}"`, resourceId: id };
      }
      case 'task': {
        const id = parseId(route.rawId);
        parseNoQuery(sp);
        const r = await db.readAs(p.ownerId, (s) => getTask(s, p.ownerId, p.allow, id));
        if (!r) throw problems.notFound();
        return { status: 200, body: r, etag: `"task-v1-${r.version}"`, resourceId: id };
      }
    }
  }

  return async (req, ctx = {}) => {
    const started = now();
    const requestId = randomUUID();
    const address = ctx.remoteAddress ?? 'unknown';
    const url = new URL(req.url);
    const route = matchRoute(url.pathname);
    const method = req.method.toUpperCase();
    const origin = req.headers.get('origin');
    const originAllowed = origin !== null && config.allowedOrigins.includes(origin);

    const entry: LogEntry = { request_id: requestId, method, route: route?.template ?? '(unmatched)', status: 0, duration_ms: 0 };

    const finish = (status: number, opts: { body?: unknown; problem?: boolean; headers?: Record<string, string>; noBody?: boolean } = {}): Response => {
      const h = new Headers(opts.headers);
      h.set('Cache-Control', 'no-store');
      h.set('X-Request-ID', requestId);
      h.append('Vary', 'Origin');
      if (originAllowed) {
        h.set('Access-Control-Allow-Origin', origin!);
        h.set('Access-Control-Expose-Headers', CORS_EXPOSE_HEADERS);
      }
      let text = '';
      if (opts.body !== undefined && !opts.noBody) {
        text = JSON.stringify(opts.body);
        h.set('Content-Type', opts.problem ? 'application/problem+json' : 'application/json');
        h.set('Content-Length', String(Buffer.byteLength(text)));
      }
      entry.status = status;
      entry.duration_ms = Math.max(0, now() - started);
      log(entry);
      const bodyless = method === 'HEAD' || status === 204 || opts.noBody === true || text === '';
      return new Response(bodyless ? null : text, { status, headers: h });
    };

    const fromError = (err: ApiError, opts: { noBody?: boolean } = {}): Response => {
      entry.error_code = err.code;
      const body = problemBody(err, requestId);
      if (method === 'HEAD') {
        // HEAD answers with the headers of the GET it stands for, Content-Length included, and no body.
        const len = Buffer.byteLength(JSON.stringify(body));
        return finish(err.status, { headers: { ...err.headers, 'Content-Type': 'application/problem+json', 'Content-Length': String(len) } });
      }
      return finish(err.status, { body, problem: true, headers: err.headers, ...opts });
    };

    try {
      if (!route) throw problems.routeNotFound();

      if (method === 'OPTIONS') {
        const gate = preflightLimiter.hit(address);
        if (!gate.allowed) return fromError(problems.rateLimited(gate.retryAfterSeconds), { noBody: true });
        if (origin !== null && !originAllowed) return fromError(problems.originNotAllowed(), { noBody: true });
        const headers: Record<string, string> = { Allow: ALLOW };
        if (originAllowed) {
          headers['Access-Control-Allow-Methods'] = ALLOW;
          headers['Access-Control-Allow-Headers'] = CORS_ALLOW_HEADERS;
          headers['Access-Control-Max-Age'] = '600';
        }
        return finish(204, { headers });
      }

      if (method !== 'GET' && method !== 'HEAD') throw problems.methodNotAllowed(ALLOW);
      const len = req.headers.get('content-length');
      if ((len !== null && len.trim() !== '0') || req.headers.has('transfer-encoding')) {
        throw problems.invalidRequest('A GET és HEAD kérésnek nem lehet törzse.');
      }

      const principal = await authenticate(req, address);
      entry.client = pseudonym('client', principal.clientId);
      entry.owner = pseudonym('owner', principal.ownerId);

      const byClient = clientLimiter.hit(principal.clientId);
      if (!byClient.allowed) throw problems.rateLimited(byClient.retryAfterSeconds);
      const byOwner = ownerLimiter.hit(principal.ownerId);
      if (!byOwner.allowed) throw problems.rateLimited(byOwner.retryAfterSeconds);

      if (!principal.scopes.has(route.scope)) throw problems.insufficientScope([route.scope]);

      const out = await dispatch(route, principal, url);
      if (out.resourceId && UUID_V4.test(out.resourceId)) entry.resource_id = out.resourceId;
      return finish(out.status, { body: out.body, headers: out.etag ? { ETag: out.etag } : {} });
    } catch (e) {
      if (e instanceof ApiError) return fromError(e);
      const code = (e as { code?: unknown } | null)?.code;
      const sqlstate = typeof code === 'string' && /^[0-9A-Z]{5}$/.test(code) ? code : undefined;
      const unavailable = e instanceof DbUnavailableError
        || (typeof code === 'string' && (UNAVAILABLE_CODES.has(code) || code === '57014' || code.startsWith('08') || code.startsWith('53') || code.startsWith('57P')));
      if (sqlstate) entry.sqlstate = sqlstate;
      entry.error_class = e instanceof Error ? e.name : 'NonError';
      return fromError(unavailable ? problems.unavailable() : problems.internal());
    }
  };
}

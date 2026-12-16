// Minimal STAND-IN for Supabase Auth (GoTrue) when no Docker stack is available. LOCAL TESTS ONLY.
// Implements only POST /signup and POST /token?grant_type=password, issuing HS256 access tokens signed with the same
// secret the local PostgREST verifies. Users live in auth.users (id, email) of the disposable database; password hashes
// (scrypt) in .local/auth-users.json. The real path (CI and `supabase start`) uses GoTrue itself.
//
//   ORG_DB_URL=postgresql://...  ORG_JWT_SECRET=<local secret>  [PORT=54381]  node dev/local-auth.mjs
import http from 'node:http';
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import pg from 'pg';

const DB = process.env.ORG_DB_URL; const SECRET = process.env.ORG_JWT_SECRET; const port = Number(process.env.PORT ?? 54381);
if (!DB || !SECRET) { console.error('ORG_DB_URL and ORG_JWT_SECRET are required'); process.exit(2); }
if (!/(127\.0\.0\.1|localhost|host=\/tmp)/.test(DB)) { console.error('refusing: local database only'); process.exit(2); }
const store = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..', '.local', 'auth-users.json');
fs.mkdirSync(path.dirname(store), { recursive: true });
const users = fs.existsSync(store) ? JSON.parse(fs.readFileSync(store, 'utf8')) : {};
const db = new pg.Pool({ connectionString: DB });

const b64 = (o) => Buffer.from(JSON.stringify(o)).toString('base64url');
function token(id, email) {
  const now = Math.floor(Date.now() / 1000);
  const body = `${b64({ alg: 'HS256', typ: 'JWT' })}.${b64({ sub: id, email, role: 'authenticated', aud: 'authenticated', is_anonymous: false, iat: now, exp: now + 3600 })}`;
  return `${body}.${crypto.createHmac('sha256', SECRET).update(body).digest('base64url')}`;
}
const session = (u) => ({ access_token: token(u.id, u.email), token_type: 'bearer', expires_in: 3600, user: { id: u.id, email: u.email } });
const send = (res, code, obj) => { res.writeHead(code, { 'content-type': 'application/json' }); res.end(JSON.stringify(obj)); };

http.createServer(async (req, res) => {
  let raw = ''; for await (const c of req) raw += c;
  let body = {}; try { body = JSON.parse(raw || '{}'); } catch { return send(res, 400, { error: 'invalid_json' }); }
  const url = new URL(req.url, 'http://x');
  const email = String(body.email ?? '').toLowerCase();
  if (req.method === 'POST' && url.pathname.endsWith('/signup')) {
    if (!email || String(body.password ?? '').length < 8) return send(res, 422, { error: 'weak_password' });
    if (users[email]) return send(res, 422, { error: 'user_already_exists' });
    const id = crypto.randomUUID(); const salt = crypto.randomBytes(16).toString('hex');
    await db.query('insert into auth.users (id, email) values ($1, $2)', [id, email]);
    users[email] = { id, email, salt, hash: crypto.scryptSync(body.password, salt, 32).toString('hex') };
    fs.writeFileSync(store, JSON.stringify(users));
    return send(res, 200, session(users[email]));
  }
  if (req.method === 'POST' && url.pathname.endsWith('/token') && url.searchParams.get('grant_type') === 'password') {
    const u = users[email];
    const ok = u && crypto.timingSafeEqual(Buffer.from(u.hash, 'hex'), crypto.scryptSync(String(body.password ?? ''), u.salt, 32));
    return ok ? send(res, 200, session(u)) : send(res, 400, { error: 'invalid_grant', error_description: 'Invalid login credentials' });
  }
  send(res, 404, { error: 'not_found' });
}).listen(port, '127.0.0.1', () => console.log(`local auth stand-in (TEST ONLY) on http://127.0.0.1:${port}`));

// Local development gateway for the organisation pilot web client. LOCAL/CI ONLY.
// Serves dist/ and forwards /auth/v1 and /rest/v1 to a LOCAL Supabase stack (or local PostgREST + dev/local-auth.mjs),
// so the browser sees one origin, like behind Supabase's own gateway.
//
//   ORG_API_URL=http://127.0.0.1:54321 ORG_ANON_KEY=<local anon key> node dev/server.mjs        (supabase start)
//   ORG_REST_URL=http://127.0.0.1:54380 ORG_AUTH_URL=http://127.0.0.1:54381 node dev/server.mjs (no Docker)
// Optional: PORT (default 5180), ORG_DEV_FAULTS=1 enables POST /__dev/drop-next-write (tests: lose one write answer).
import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..', 'dist');
const api = process.env.ORG_API_URL;
const rest = process.env.ORG_REST_URL ?? (api && `${api}/rest/v1`);
const auth = process.env.ORG_AUTH_URL ?? (api && `${api}/auth/v1`);
const anonKey = process.env.ORG_ANON_KEY ?? '';
const port = Number(process.env.PORT ?? 5180);
const faults = process.env.ORG_DEV_FAULTS === '1';
if (!rest || !auth) { console.error('set ORG_API_URL, or ORG_REST_URL and ORG_AUTH_URL'); process.exit(2); }
for (const u of [rest, auth]) {
  const host = new URL(u).hostname;
  if (!['127.0.0.1', 'localhost', '::1'].includes(host)) { console.error(`refusing non-local target ${host}: this gateway is for local stacks only`); process.exit(2); }
}
if (!fs.existsSync(path.join(root, 'index.html'))) { console.error('run "npm run build" first'); process.exit(2); }

const TYPES = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript', '.css': 'text/css', '.json': 'application/json' };
let dropNextWrite = false;
const WRITES = /\/rpc\/nexora_org_(task_create|task_update|task_assign|admin_grant|admin_revoke|admin_member_add|admin_member_update|admin_project_create|admin_project_update)$/;

function forward(req, res, base, prefix) {
  const target = new URL(base);
  const url = new URL(req.url, 'http://x');
  const pathname = target.pathname.replace(/\/$/, '') + url.pathname.slice(prefix.length) + url.search;
  const headers = { ...req.headers, host: target.host };
  if (anonKey && !headers.apikey) headers.apikey = anonKey;
  const drop = dropNextWrite && req.method === 'POST' && WRITES.test(url.pathname);
  if (drop) dropNextWrite = false;
  const up = http.request({ hostname: target.hostname, port: target.port, method: req.method, path: pathname, headers }, (ur) => {
    // The server finished; the answer is lost half-way (some bytes arrive, so the browser cannot silently resend).
    if (drop) { ur.resume(); ur.on('end', () => { res.writeHead(200, { 'content-type': 'application/json', 'content-length': '4096' }); res.write('{'); setTimeout(() => res.destroy(), 50); }); return; }
    res.writeHead(ur.statusCode ?? 502, ur.headers);
    ur.pipe(res);
  });
  up.on('error', () => { res.writeHead(502); res.end(); });
  req.pipe(up);
}

http.createServer((req, res) => {
  const p = new URL(req.url, 'http://x').pathname;
  if (p.startsWith('/rest/v1/')) return forward(req, res, rest, '/rest/v1');
  if (p.startsWith('/auth/v1/')) return forward(req, res, auth, '/auth/v1');
  if (p === '/config.json') { res.writeHead(200, { 'content-type': 'application/json', 'cache-control': 'no-store' }); res.end(JSON.stringify({ anonKey })); return; }
  if (faults && p === '/__dev/drop-next-write' && req.method === 'POST') { dropNextWrite = true; res.writeHead(204); res.end(); return; }
  const f = path.join(root, p === '/' ? 'index.html' : p);
  if (!f.startsWith(root) || !fs.existsSync(f) || fs.statSync(f).isDirectory()) { res.writeHead(404); res.end('not found'); return; }
  res.writeHead(200, { 'content-type': TYPES[path.extname(f)] ?? 'application/octet-stream', 'cache-control': 'no-store',
    'content-security-policy': "default-src 'self'; style-src 'self'; script-src 'self'; connect-src 'self'; frame-ancestors 'none'" });
  fs.createReadStream(f).pipe(res);
}).listen(port, '127.0.0.1', () => console.log(`Nexora org pilot (local test): http://127.0.0.1:${port}/  -> REST ${rest}, Auth ${auth}${faults ? ' [faults on]' : ''}`));

// Seeds a LOCAL stack with the demo organisation and two test accounts. Synthetic data only. LOCAL ONLY.
//   ORG_BASE_URL=http://127.0.0.1:5180  (the dev gateway: dev/server.mjs)  ORG_DB_URL=<local db>  node scripts/seed.mjs
// Creates: "Alfa Kft. (teszt)" with admin admin.teszt@example.test and member eva.teszt@example.test (random passwords,
// printed once and written to org-web/.local/test-accounts.txt, which git ignores); project "Beszerzés (teszt)"; the
// admin grants itself Szerkesztő (an audited self-grant) and creates two tasks. Éva gets NO project right here:
// granting it is the first step of the browser walk-through.
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import pg from 'pg';

const base = process.env.ORG_BASE_URL ?? 'http://127.0.0.1:5180';
const DB = process.env.ORG_DB_URL ?? 'postgresql://postgres:postgres@127.0.0.1:54322/postgres';
if (!/(127\.0\.0\.1|localhost)/.test(base) || !/(127\.0\.0\.1|localhost|host=\/tmp)/.test(DB)) { console.error('refusing: local only'); process.exit(2); }
const cfg = await (await fetch(`${base}/config.json`)).json();
const H = { apikey: cfg.anonKey, 'content-type': 'application/json' };
const pw = () => `T-${crypto.randomBytes(9).toString('base64url')}`;

function rid() {
  const b = crypto.randomBytes(16); let ms = BigInt(Date.now());
  for (let i = 5; i >= 0; i--) { b[i] = Number(ms & 0xffn); ms >>= 8n; }
  b[6] = 0x70 | (b[6] & 0x0f); b[8] = 0x80 | (b[8] & 0x3f);
  const x = b.toString('hex'); return `${x.slice(0, 8)}-${x.slice(8, 12)}-${x.slice(12, 16)}-${x.slice(16, 20)}-${x.slice(20)}`;
}
async function account(email) {
  const password = pw();
  const r = await fetch(`${base}/auth/v1/signup`, { method: 'POST', headers: H, body: JSON.stringify({ email, password }) });
  const j = await r.json();
  if (!r.ok || !j.access_token) throw new Error(`signup ${email}: ${r.status} ${JSON.stringify(j).slice(0, 200)}`);
  return { email, password, id: j.user.id, token: j.access_token };
}
async function rpc(u, fn, args) {
  const r = await fetch(`${base}/rest/v1/rpc/nexora_org_${fn}`, { method: 'POST', headers: { ...H, authorization: `Bearer ${u.token}` },
    body: JSON.stringify({ ...args, p_request_id: rid() }) });
  const j = await r.json(); if (!r.ok) throw new Error(`${fn}: ${r.status} ${JSON.stringify(j)}`); return j;
}

const suffix = process.env.ORG_SEED_SUFFIX ?? '';
const admin = await account(`admin.teszt${suffix}@example.test`);
const eva = await account(`eva.teszt${suffix}@example.test`);
const db = new pg.Client({ connectionString: DB }); await db.connect();
const org = (await db.query("select nexora_org.create_org('Alfa Kft. (teszt)', $1) as id", [admin.id])).rows[0].id;   // operator step
await db.end();
await rpc(admin, 'admin_member_add', { p_org: org, p_email: eva.email, p_role: 'member' });
const project = (await rpc(admin, 'admin_project_create', { p_org: org, p_name: 'Beszerzés (teszt)' })).project.id;
await rpc(admin, 'admin_grant', { p_project: project, p_user: admin.id, p_role: 'editor' });   // audited self-grant
for (const title of ['Ajánlatkérés: irodaszer', 'Szállítói szerződés átnézése']) await rpc(admin, 'task_create', { p_project: project, p_input: { title } });

const out = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..', '.local', 'test-accounts.txt');
fs.mkdirSync(path.dirname(out), { recursive: true });
const text = `LOCAL TEST ACCOUNTS (synthetic, disposable stack only)\nadmin: ${admin.email}  ${admin.password}\nmember: ${eva.email}  ${eva.password}\norg: ${org}\nproject: ${project}\n`;
fs.writeFileSync(out, text);
console.log(text);

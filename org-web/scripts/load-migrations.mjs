// Loads the domain bootstrap and every migration into a LOCAL Supabase stack's database (after `supabase start`),
// exactly like .github/workflows/http-integration.yml does. Cross-platform (no psql needed). LOCAL ONLY.
//   node scripts/load-migrations.mjs      (defaults: the stack's own local ports and demo passwords)
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import pg from 'pg';

const repo = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..', '..');
const admin = process.env.ORG_DB_ADMIN_URL ?? 'postgresql://supabase_admin:postgres@127.0.0.1:54322/postgres';
const app = process.env.ORG_DB_URL ?? 'postgresql://postgres:postgres@127.0.0.1:54322/postgres';
for (const u of [admin, app]) if (!/@(127\.0\.0\.1|localhost):/.test(u)) { console.error('refusing: local database only'); process.exit(2); }

const boot = fs.readFileSync(path.join(repo, 'supabase/tests/00_bootstrap_local.sql'), 'utf8').split('\n');
async function run(url, sql, label) {
  const c = new pg.Client({ connectionString: url }); await c.connect();
  try { await c.query(sql); console.log(`ok  ${label}`); } finally { await c.end(); }
}
const probe = new pg.Client({ connectionString: app }); await probe.connect();
const loaded = (await probe.query("select to_regnamespace('nexora_org') is not null as x")).rows[0].x;
await probe.end();
if (loaded) { console.log('nexora_org already present: nothing to do (run `supabase db reset` for a clean stack)'); process.exit(0); }
// the automatic-RLS event trigger needs a superuser; the rest is the initial domain schema without the auth/role stubs
await run(admin, boot.slice(24, 39).join('\n'), 'bootstrap: rls_auto_enable (lines 25-39)');
await run(app, boot.slice(40).join('\n'), 'bootstrap: initial domain schema (lines 41+)');
const dir = path.join(repo, 'supabase/migrations');
for (const f of fs.readdirSync(dir).filter((x) => x.endsWith('.sql')).sort()) await run(app, fs.readFileSync(path.join(dir, f), 'utf8'), f);
await run(app, "notify pgrst, 'reload schema'", 'PostgREST schema reload');

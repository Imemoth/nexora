// A disposable PostgreSQL database built from the REAL repository migrations (fixture + every migration in filename order).
// Connection settings come from the standard libpq variables (PGHOST, PGPORT, PGUSER, PGPASSWORD), exactly like
// supabase/tests/run_local.sh. Refuses anything but a local server. Never touches a hosted project.
import { randomBytes } from 'node:crypto';
import { readdirSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import pg from 'pg';

const SUPABASE = join(import.meta.dirname, '..', '..', '..', 'supabase');
export const API_ROLE_PASSWORD = 'test-only-password-not-a-secret';

export interface TestDatabase {
  name: string;
  admin: pg.Pool;     // superuser: seeding and token registration (the admin side)
  api: pg.Pool;       // the runtime role nexora_api, as the API process connects
  close(): Promise<void>;
}

function assertLocal(): void {
  const host = process.env.PGHOST ?? 'localhost';
  if (!(host === 'localhost' || host === '127.0.0.1' || host === '::1' || host.startsWith('/'))) {
    throw new Error(`refusing to run against a non-local server: PGHOST=${host}`);
  }
}

/** Tracks the clients of a pool; the returned function resolves once every client that pool ever opened has finished closing (call it after end()). */
function whenClosed(pool: pg.Pool, timeoutMs = 10_000): () => Promise<void> {
  const open = new Set<unknown>();
  pool.on('connect', (c) => open.add(c));
  pool.on('remove', (c) => open.delete(c)); // emitted when client.end() has completed
  return () => open.size === 0 ? Promise.resolve() : new Promise<void>((resolve, reject) => {
    const timer = setTimeout(() => { pool.off('remove', check); reject(new Error(`${open.size} test connection(s) did not close within ${timeoutMs} ms`)); }, timeoutMs);
    function check() { if (open.size === 0) { clearTimeout(timer); pool.off('remove', check); resolve(); } }
    pool.on('remove', check);
  });
}

export async function createTestDatabase(): Promise<TestDatabase> {
  assertLocal();
  const name = `nx_api_${randomBytes(5).toString('hex')}`;
  const boot = new pg.Pool({ database: 'postgres', max: 1 });
  try {
    await boot.query(`create database ${name}`);
  } catch (e) {
    await boot.end();
    throw new Error(`cannot reach the disposable PostgreSQL (set PGHOST/PGPORT/PGUSER): ${(e as Error).message}`, { cause: e });
  }
  const rolesExist = (await boot.query(`select 1 from pg_roles where rolname = 'anon'`)).rowCount === 1;

  const admin = new pg.Pool({ database: name, max: 4 });
  let fixture = readFileSync(join(SUPABASE, 'tests', '00_bootstrap_local.sql'), 'utf8');
  if (rolesExist) fixture = fixture.split('\n').filter((l) => !l.startsWith('create role')).join('\n'); // roles are cluster-global
  await admin.query(fixture);
  for (const f of readdirSync(join(SUPABASE, 'migrations')).filter((x) => x.endsWith('.sql')).sort()) {
    await admin.query(readFileSync(join(SUPABASE, 'migrations', f), 'utf8'));
  }
  // The login password of the runtime role is a deployment detail: local test value only, never in a migration.
  await boot.query(`alter role nexora_api login password '${API_ROLE_PASSWORD}'`);
  const api = new pg.Pool({ database: name, user: 'nexora_api', password: API_ROLE_PASSWORD, max: 4 });

  // No blanket 'error' handler on purpose: an unexpected error on a pooled test connection must fail the test. The one expected
  // source of such errors, the forced DROP DATABASE terminating a client that is still closing, is removed by closing in order.
  const drainAdmin = whenClosed(admin);
  const drainApi = whenClosed(api);

  return {
    name,
    admin,
    api,
    async close() {
      // pg-pool resolves end() as soon as its client list is empty, i.e. before the clients have finished closing their sockets. Dropping
      // the database in that window terminates a backend whose client is still closing, and the client reports "terminating connection
      // due to administrator command" with nobody listening. Wait until every client is really closed, then drop.
      await api.end();
      await drainApi();
      await admin.end();
      await drainAdmin();
      await boot.query(`drop database if exists ${name} with (force)`);
      await boot.end();
    },
  };
}

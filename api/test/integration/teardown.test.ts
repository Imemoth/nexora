// Teardown order of the disposable test database (support/pg.ts).
// pg-pool resolves pool.end() as soon as its client list is empty, which is BEFORE the clients have finished closing their sockets. The
// forced DROP DATABASE that follows then terminates a backend whose client is still closing, the client reports
// "terminating connection due to administrator command" and, with no 'error' listener on the pool, that is an uncaught exception that
// fails an otherwise green test file (seen once in CI). The fix is to wait until every client is really closed before dropping the
// database, NOT to swallow pool errors: an unexpected error on a pooled test connection must still fail the test.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import pg from 'pg';
import { createTestDatabase } from '../support/pg.ts';

test('closing a test database does not race the forced DROP DATABASE, even when clients close slowly', async () => {
  const realEnd = pg.Client.prototype.end as (this: pg.Client, cb?: (err?: Error) => void) => unknown;
  const uncaught: string[] = [];
  const onUncaught = (e: Error) => { uncaught.push(e.message); };
  process.on('uncaughtException', onUncaught);
  // A loaded CI runner, simulated: every client needs 150 ms to finish closing after it was told to.
  (pg.Client.prototype as any).end = function (this: pg.Client, cb?: (err?: Error) => void) {
    if (cb) { setTimeout(() => realEnd.call(this, cb), 150); return undefined; }
    return new Promise<void>((resolve, reject) => setTimeout(() => (realEnd.call(this) as Promise<void>).then(resolve, reject), 150));
  };
  let name = '';
  try {
    const db = await createTestDatabase();
    name = db.name;
    await Promise.all([1, 2, 3].map(() => db.admin.query('select 1')).concat([1, 2].map(() => db.api.query('select 1'))));
    await db.close();
    await new Promise((r) => setTimeout(r, 600)); // let a late socket error surface
  } finally {
    (pg.Client.prototype as any).end = realEnd;
    process.off('uncaughtException', onUncaught);
  }
  assert.deepEqual(uncaught, [], 'no background error during teardown');
  const probe = new pg.Client({ database: 'postgres' });
  await probe.connect();
  try {
    assert.equal((await probe.query('select 1 from pg_database where datname = $1', [name])).rowCount, 0, 'the database is dropped');
  } finally { await probe.end(); }
});

test('pool errors are not swallowed: no blanket error handler on the test pools', async () => {
  const db = await createTestDatabase();
  try {
    assert.equal(db.admin.listenerCount('error'), 0, 'admin pool');
    assert.equal(db.api.listenerCount('error'), 0, 'api pool (the API under test adds its own through createPgDb)');
  } finally { await db.close(); }
});

// Local demo: builds a DISPOSABLE PostgreSQL database from the repository migrations, fills it with synthetic accounts, tasks
// and tokens, and serves the API on loopback so curl / Postman can be tried by hand. Nothing here touches a hosted project.
//   PGHOST=localhost PGPORT=54329 PGUSER=postgres node tools/demo-server.ts <out.json> [port]
// The synthetic tokens/JWTs are written to <out.json> (keep it out of the repository) and the database is dropped on exit.
import { writeFileSync } from 'node:fs';
import { createServer } from 'node:http';
import { createHandler } from '../src/handler.ts';
import { createPgDb } from '../src/db.ts';
import { toNodeListener } from '../src/node-server.ts';
import { buildWorld, testConfig, ORIGIN_OK } from '../test/support/world.ts';

const out = process.argv[2];
const port = Number(process.argv[3] ?? 8787);
if (!out) throw new Error('usage: node tools/demo-server.ts <out.json> [port]');

const w = await buildWorld();
const handler = createHandler({
  db: createPgDb(w.db.api, 5000),
  config: testConfig({ rate: { readPerClientPerMinute: 120, readPerOwnerPerMinute: 240, preflightPerAddressPerMinute: 120, authFailuresPerAddressPerMinute: 30, writePerClientPerMinute: 100_000, writePerOwnerPerMinute: 100_000 } }),
  now: Date.now,
  log: (e) => process.stdout.write(`${JSON.stringify(e)}\n`),
});
const server = createServer(toNodeListener(handler));
server.listen(port, '127.0.0.1', () => {
  writeFileSync(out, JSON.stringify({ baseUrl: `http://127.0.0.1:${port}`, origin: ORIGIN_OK, ids: w.ids, tokens: w.tokens, jwts: w.jwts }, null, 2));
  process.stderr.write(`demo API on http://127.0.0.1:${port}, fixture written to ${out}\n`);
});
const stop = async () => { server.close(); await w.close(); process.exit(0); };
process.on('SIGINT', () => void stop());
process.on('SIGTERM', () => void stop());

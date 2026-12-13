// Node adapter: binds the framework-free handler to a loopback HTTP server. It converts the incoming message into a Fetch
// Request (never reading a body: round 1 serves only body-less methods) and writes the Response back. It never logs request
// content; the one startup line carries no secret. Listening beyond loopback is a deployment decision made in front of it.
import { createServer } from 'node:http';
import { Pool } from 'pg';
import { loadConfig } from './config.ts';
import { createPgDb } from './db.ts';
import { createHandler, type ApiHandler } from './handler.ts';

export function toNodeListener(handler: ApiHandler) {
  return async (req: import('node:http').IncomingMessage, res: import('node:http').ServerResponse): Promise<void> => {
    try {
      const headers = new Headers();
      for (const [k, v] of Object.entries(req.headers)) {
        if (Array.isArray(v)) for (const x of v) headers.append(k, x);
        else if (v !== undefined) headers.set(k, v);
      }
      const url = `http://${req.headers.host ?? 'localhost'}${req.url ?? '/'}`;
      const response = await handler(new Request(url, { method: req.method ?? 'GET', headers }), { remoteAddress: req.socket.remoteAddress ?? 'unknown' });
      res.writeHead(response.status, Object.fromEntries(response.headers));
      res.end(Buffer.from(await response.arrayBuffer()));
      req.resume();
    } catch {
      if (!res.headersSent) res.writeHead(500, { 'Content-Type': 'application/problem+json', 'Cache-Control': 'no-store' });
      res.end(JSON.stringify({ type: 'urn:nexora:problem:internal-error', title: 'Belső hiba', status: 500, code: 'internal_error' }));
    }
  };
}

if (import.meta.main) {
  const cfg = loadConfig(process.env);
  const pool = new Pool({ connectionString: cfg.databaseUrl, max: 10, connectionTimeoutMillis: 3000, idleTimeoutMillis: 30_000 });
  const handler = createHandler({ db: createPgDb(pool, cfg.api.statementTimeoutMs), config: cfg.api, now: Date.now, log: (e) => process.stdout.write(`${JSON.stringify(e)}\n`) });
  const server = createServer(toNodeListener(handler));
  server.requestTimeout = 10_000;
  server.headersTimeout = 5_000;
  server.listen(cfg.port, cfg.host, () => process.stderr.write(`nexora-api listening on ${cfg.host}:${cfg.port}\n`));
  const stop = () => { server.close(() => { void pool.end().finally(() => process.exit(0)); }); };
  process.on('SIGINT', stop);
  process.on('SIGTERM', stop);
}

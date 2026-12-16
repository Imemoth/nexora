// The database boundary. The API connects as the narrow role `nexora_api`. Every data read runs in its own READ ONLY
// transaction in which the session becomes the `authenticated` role with the caller's id in request.jwt.claims, exactly the
// way Supabase's own API does it, so row-level security is the enforcement and the explicit owner filter in queries.ts is a
// second wall. `SET LOCAL` and `set_config(..., true)` end with the transaction, so a pooled connection carries no identity
// from one request to the next.
import type pg from 'pg';

export interface TokenGrant {
  tokenId: string;
  clientId: string;
  ownerId: string;
  scopes: string[];
  projectIds: string[] | null;
}

export interface Session {
  query<R = Record<string, unknown>>(sql: string, params?: unknown[]): Promise<R[]>;
}

export interface Db {
  lookupToken(hash: Buffer): Promise<TokenGrant | null>;
  readAs<T>(ownerId: string, fn: (s: Session) => Promise<T>): Promise<T>;
  /** One read-write transaction as the runtime role itself (no role switch): the caller's id in the claims is the only identity the
   *  SECURITY DEFINER write functions accept. Everything commits together or not at all. */
  writeAs<T>(ownerId: string, fn: (s: Session) => Promise<T>): Promise<T>;
}

export class DbUnavailableError extends Error {
  constructor(cause: unknown) {
    super('database unavailable', { cause });
    this.name = 'DbUnavailableError';
  }
}

export function createPgDb(pool: pg.Pool, statementTimeoutMs: number): Db {
  pool.on('error', () => { /* an idle connection dropped; the next checkout reconnects */ });

  const connect = async (): Promise<pg.PoolClient> => {
    try {
      return await pool.connect();
    } catch (e) {
      throw new DbUnavailableError(e);
    }
  };

  return {
    async lookupToken(hash) {
      let rows: Array<{ token_id: string; client_id: string; owner_id: string; scopes: string[]; project_ids: string[] | null }>;
      try {
        rows = (await pool.query('select token_id, client_id, owner_id, scopes, project_ids from nexora_rest.token_lookup($1)', [hash])).rows;
      } catch (e) {
        throw new DbUnavailableError(e);
      }
      const r = rows[0];
      return r ? { tokenId: r.token_id, clientId: r.client_id, ownerId: r.owner_id, scopes: r.scopes, projectIds: r.project_ids } : null;
    },

    async readAs(ownerId, fn) {
      const client = await connect();
      let broken = false;
      try {
        await client.query('begin read only');
        await client.query(
          `select set_config('request.jwt.claims', $1, true), set_config('statement_timeout', $2, true)`,
          [JSON.stringify({ sub: ownerId, role: 'authenticated' }), String(statementTimeoutMs)]);
        await client.query('set local role authenticated');
        const result = await fn({ query: async (sql, params) => (await client.query(sql, params as unknown[] | undefined)).rows });
        await client.query('commit');
        return result;
      } catch (e) {
        try { await client.query('rollback'); } catch { broken = true; }
        throw e;
      } finally {
        client.release(broken);
      }
    },

    async writeAs(ownerId, fn) {
      const client = await connect();
      let broken = false;
      try {
        await client.query('begin');
        await client.query(
          `select set_config('request.jwt.claims', $1, true), set_config('statement_timeout', $2, true), set_config('lock_timeout', $2, true)`,
          [JSON.stringify({ sub: ownerId, role: 'authenticated' }), String(statementTimeoutMs)]);
        const result = await fn({ query: async (sql, params) => (await client.query(sql, params as unknown[] | undefined)).rows });
        await client.query('commit');
        return result;
      } catch (e) {
        try { await client.query('rollback'); } catch { broken = true; }
        throw e;
      } finally {
        client.release(broken);
      }
    },
  };
}

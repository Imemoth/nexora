// Synthetic data only. Rows are written as the database owner (the admin side), the way the sync RPCs would leave them;
// the guard triggers stamp version / created_at / change_seq, so the data is real server state.
import { randomUUID } from 'node:crypto';
import type pg from 'pg';
import { generateToken } from '../../src/token.ts';

type Q = pg.Pool | pg.PoolClient;

export async function seedUser(q: Q, opts: { anonymous?: boolean } = {}): Promise<string> {
  const id = randomUUID();
  await q.query('insert into auth.users (id, is_anonymous) values ($1, $2)', [id, opts.anonymous ?? false]);
  return id;
}

export async function seedProject(q: Q, owner: string, name: string, opts: { sortOrder?: number | string; deleted?: boolean; archived?: boolean } = {}): Promise<string> {
  const id = randomUUID();
  await q.query('insert into public.projects (id, owner_id, name, sort_order, is_archived) values ($1, $2, $3, $4, $5)',
    [id, owner, name, opts.sortOrder ?? 0, opts.archived ?? false]);
  if (opts.deleted) await q.query('update public.projects set deleted_at = now() where id = $1', [id]);
  return id;
}

export interface TaskSeed {
  title: string; status?: string; priority?: string; notes?: string; parent?: string | null;
  dueDate?: string | null; dueTime?: string | null; sortOrder?: number | string; completedAt?: string | null; deleted?: boolean;
}

export async function seedTask(q: Q, owner: string, project: string, t: TaskSeed): Promise<string> {
  const id = randomUUID();
  await q.query(
    `insert into public.tasks (id, project_id, owner_id, parent_id, title, notes, status, priority, due_date, due_time, sort_order)
     values ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11)`,
    [id, project, owner, t.parent ?? null, t.title, t.notes ?? '', t.status ?? 'open', t.priority ?? 'none', t.dueDate ?? null, t.dueTime ?? null, t.sortOrder ?? 0]);
  if (t.completedAt) await q.query('update public.tasks set completed_at = $2 where id = $1', [id, t.completedAt]);
  if (t.deleted) await q.query('update public.tasks set deleted_at = now() where id = $1', [id]);
  return id;
}

/** The admin-side helper: registers a token (digest only) and returns the one-time plaintext. */
export async function mintToken(admin: pg.Pool, owner: string, opts: { scopes: string[]; projectIds?: string[] | null; expiresInSeconds?: number; clientId?: string | null; name?: string }): Promise<{ token: string; tokenId: string; clientId: string }> {
  const { token, hash } = generateToken();
  const r = await admin.query<{ id: string; client_id: string }>(
    `insert into nexora_rest.tokens (owner_id, client_id, name, scopes, project_ids, expires_at, token_hash)
     values ($1, coalesce($2, gen_random_uuid()), $3, $4, $5, now() + make_interval(secs => $6), $7) returning id, client_id`,
    [owner, opts.clientId ?? null, opts.name ?? 'synthetic test token', opts.scopes, opts.projectIds ?? null, opts.expiresInSeconds ?? 3600, hash]);
  return { token, tokenId: r.rows[0]!.id, clientId: r.rows[0]!.client_id };
}

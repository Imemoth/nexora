// A synthetic stand-in for the desktop client at the DATABASE boundary: it calls the same RPCs the Flutter sync engine calls
// (nexora_register_device, nexora_sync_push, nexora_sync_pull) as the `authenticated` role with the account's claims, and
// commits, so the REST API (a different connection) sees exactly what a second device would. Synthetic data only.
import { randomUUID } from 'node:crypto';
import type pg from 'pg';

export interface PushResult { status: string; applied_version: number; error_code?: string; conflict?: { kind: string }; [k: string]: any }
export interface PullChange { entity_type: string; row: { id: string; version: number; title?: string; name?: string; deleted_at: string | null; trashed_at: string | null; [k: string]: any } }

export function desktop(admin: pg.Pool, owner: string) {
  const device = randomUUID();
  async function rpc<T>(sql: string, params: unknown[]): Promise<T> {
    const c = await admin.connect();
    try {
      await c.query('begin');
      await c.query(`select set_config('request.jwt.claims', $1, true)`,
        [JSON.stringify({ role: 'authenticated', aud: 'authenticated', sub: owner, is_anonymous: false, app_metadata: { provider: 'email' }, user_metadata: {} })]);
      await c.query('set local role authenticated');
      const r = await c.query(sql, params);
      await c.query('reset role');
      await c.query('commit');
      return r.rows[0].r as T;
    } catch (e) { await c.query('rollback').catch(() => {}); throw e; } finally { c.release(); }
  }
  let registered = false;
  const ensure = async () => { if (!registered) { await rpc('select public.nexora_register_device($1, $2) as r', [device, 'synthetic desktop']); registered = true; } };
  const op = async (entity: 'project' | 'task', id: string, type: string, base: number | null, patch?: unknown): Promise<PushResult> => {
    await ensure();
    const o: Record<string, unknown> = { operation_id: randomUUID(), entity_type: entity, entity_id: id, op_type: type };
    if (base !== null) o.base_version = base;
    if (patch !== undefined) o.patch = patch;
    const r = await rpc<{ results: PushResult[] }>('select public.nexora_sync_push($1, $2::jsonb) as r', [device, JSON.stringify([o])]);
    return r.results[0]!;
  };
  return {
    device,
    update: (entity: 'project' | 'task', id: string, base: number, patch: unknown) => op(entity, id, 'update', base, patch),
    /** Trash an entity and (explicit manifest) its live descendants in one batch, like the Trash UI does. */
    trash: (entity: 'project' | 'task', id: string, base: number, tree: Array<{ id: string; base_version: number }> = []) => {
      const batch = randomUUID();
      return op(entity, id, 'trash', base, { batch_id: batch, tree }).then((r) => ({ ...r, batch }));
    },
    restore: (entity: 'project' | 'task', id: string, base: number, batch: string) => op(entity, id, 'restore', base, { batch_id: batch }),
    purge: (entity: 'project' | 'task', id: string, base: number) => op(entity, id, 'delete', base),
    async pull(cursor = 0): Promise<{ changes: PullChange[]; next_cursor: number; has_more: boolean }> {
      await ensure();
      const all: PullChange[] = []; let cur: number = cursor; let last: any;
      do {
        last = await rpc('select public.nexora_sync_pull($1, $2, 200) as r', [device, cur]);
        all.push(...last.changes); cur = last.next_cursor;
      } while (last.has_more);
      return { changes: all, next_cursor: cur as number, has_more: false };
    },
  };
}

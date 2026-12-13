// The write operations: one call to one SECURITY DEFINER function per request, inside one read-write transaction.
// All state decisions (version check, hierarchy, due pairing, completed_at, last project, idempotent replay) happen in that
// function, under the per-owner lock, so check and write cannot interleave with a desktop push or another API call.
// This module only maps the function's domain errors (SQLSTATE NXR01/NXR02) to HTTP problems.
import { createHash } from 'node:crypto';
import type { Db } from './db.ts';
import { ApiError, problems, type FieldError } from './problem.ts';
import type { ProjectInput, TaskInput } from './validate.ts';
import { canonicalProject, canonicalTask } from './validate.ts';

export interface Actor { ownerId: string; clientId: string; allow: string[] | null }
export interface Created { replayed: boolean; row: Record<string, unknown> }
export interface Updated { changed: boolean; row: Record<string, unknown> }

const digest = (s: string): Buffer => createHash('sha256').update(s, 'utf8').digest();

const FIELD_MESSAGES: Record<string, string> = {
  requires_due_date: 'Időpont csak dátummal együtt adható meg.',
  invalid_reference: 'A hivatkozott szülő nem használható.',
  out_of_range: 'Az érték kívül esik a megengedett tartományon.',
};

export function mapWriteError(e: unknown): unknown {
  const code = (e as { code?: unknown } | null)?.code;
  const message = (e as { message?: unknown } | null)?.message;
  if (code === 'NXR01' && typeof message === 'string') {
    switch (message) {
      case 'not_found': return problems.notFound();
      case 'stale_version': return problems.staleVersion();
      case 'idempotency_conflict': return problems.idempotencyConflict();
      case 'resource_not_empty': return problems.resourceNotEmpty();
      case 'last_project': return problems.lastProject();
      case 'blocked_by_conflict': return problems.blockedByConflict();
      case 'forbidden_scope':
        return new ApiError(403, 'insufficient_scope', 'Hiányzó jogosultság', 'Projekt létrehozásához a tokenen nem lehet projektlista-korlát.');
    }
    return e;
  }
  if (code === 'NXR02' && typeof message === 'string') {
    const detail = (e as { detail?: unknown }).detail;
    const c = typeof detail === 'string' ? detail : 'invalid_value';
    const err: FieldError = { field: message, code: c, message: FIELD_MESSAGES[c] ?? 'Érvénytelen érték.' };
    return problems.validationFailed([err]);
  }
  // The identity was verified before the call; the database refusing it anyway (user gone, anonymous) is an authentication failure.
  if (code === '28000' || code === '42501') return problems.invalidToken();
  return e;
}

async function call<T>(db: Db, a: Actor, sql: string, params: unknown[]): Promise<T> {
  try {
    const rows = await db.writeAs(a.ownerId, (s) => s.query<{ r: T }>(sql, params));
    return rows[0]!.r;
  } catch (e) {
    throw mapWriteError(e);
  }
}

export const createProject = (db: Db, a: Actor, key: string, input: ProjectInput): Promise<Created> =>
  call(db, a, 'select nexora_rest.project_create($1::uuid[], $2, $3, $4, $5, $6::int) as r',
    [a.allow, a.clientId, key, digest(canonicalProject(input)), input.name, input.sort_order ?? null]);

export const updateProject = (db: Db, a: Actor, id: string, tag: string, patch: ProjectInput): Promise<Updated> =>
  call(db, a, 'select nexora_rest.project_update($1::uuid[], $2::uuid, $3, $4::jsonb) as r', [a.allow, id, tag, JSON.stringify(patch)]);

export const deleteProject = async (db: Db, a: Actor, id: string, tag: string): Promise<void> => {
  await call(db, a, 'select nexora_rest.project_delete($1::uuid[], $2::uuid, $3) as r', [a.allow, id, tag]);
};

export const createTask = (db: Db, a: Actor, key: string, input: TaskInput): Promise<Created> =>
  call(db, a, 'select nexora_rest.task_create($1::uuid[], $2, $3, $4, $5::jsonb) as r',
    [a.allow, a.clientId, key, digest(canonicalTask(input)), JSON.stringify(input)]);

export const updateTask = (db: Db, a: Actor, id: string, tag: string, patch: TaskInput): Promise<Updated> =>
  call(db, a, 'select nexora_rest.task_update($1::uuid[], $2::uuid, $3, $4::jsonb) as r', [a.allow, id, tag, JSON.stringify(patch)]);

export const deleteTask = async (db: Db, a: Actor, id: string, tag: string): Promise<void> => {
  await call(db, a, 'select nexora_rest.task_delete($1::uuid[], $2::uuid, $3) as r', [a.allow, id, tag]);
};

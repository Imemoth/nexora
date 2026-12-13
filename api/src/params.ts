// Strict parsing of the documented query parameters. Unknown or repeated parameters are rejected (422), never ignored:
// a typo such as `statuss=done` must not silently return an unfiltered list.
import { problems, type FieldError } from './problem.ts';

export const UUID_V4 = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;
export const TASK_STATUSES = ['open', 'in_progress', 'review', 'done', 'archived'] as const;
export const TASK_PRIORITIES = ['none', 'low', 'medium', 'high'] as const;
export type TaskStatus = (typeof TASK_STATUSES)[number];
export type TaskPriority = (typeof TASK_PRIORITIES)[number];

export interface ProjectListQuery { limit: number; cursor: string | null; q: string | null }
export interface TaskListQuery extends ProjectListQuery {
  projectId: string | null;
  parentId: string | null; // a UUID or the literal "root"
  status: TaskStatus | null;
  priority: TaskPriority | null;
  dueFrom: string | null;
  dueTo: string | null;
}

export function parseId(raw: string): string {
  if (!UUID_V4.test(raw)) throw problems.invalidId('azonosító');
  return raw;
}

class Reader {
  readonly errors: FieldError[] = [];
  private readonly sp: URLSearchParams;
  constructor(sp: URLSearchParams, allowed: readonly string[]) {
    this.sp = sp;
    for (const key of new Set(sp.keys())) {
      if (!allowed.includes(key)) this.err(key, 'unknown_parameter', 'Ismeretlen lekérdezési paraméter.');
      else if (sp.getAll(key).length > 1) this.err(key, 'duplicate_parameter', 'A paraméter csak egyszer szerepelhet.');
    }
  }
  err(field: string, code: string, message: string): void {
    if (!this.errors.some((e) => e.field === field)) this.errors.push({ field, code, message });
  }
  raw(name: string): string | null {
    return this.sp.getAll(name).length === 1 ? (this.sp.get(name) ?? null) : null;
  }
  has(name: string): boolean {
    return this.sp.getAll(name).length === 1;
  }
  done(): void {
    if (this.errors.length > 0) throw problems.validationFailed(this.errors);
  }
}

function readCommon(r: Reader): ProjectListQuery {
  let limit = 25;
  if (r.has('limit')) {
    const v = r.raw('limit') ?? '';
    if (!/^[0-9]{1,4}$/.test(v) || Number(v) < 1 || Number(v) > 100) r.err('limit', 'invalid_value', 'A limit 1 és 100 közötti egész szám.');
    else limit = Number(v);
  }
  let q: string | null = null;
  if (r.has('q')) {
    const v = (r.raw('q') ?? '').trim();
    const len = [...v].length;
    if (len < 1 || len > 100) r.err('q', 'invalid_value', 'A q trimmelve 1–100 karakter.');
    else q = v;
  }
  // The cursor's content is verified later (400 invalid_cursor); only its presence is read here.
  const cursor = r.has('cursor') ? (r.raw('cursor') ?? '') : null;
  return { limit, cursor, q };
}

function isRealDate(v: string): boolean {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(v);
  if (!m) return false;
  const [y, mo, d] = [Number(m[1]), Number(m[2]), Number(m[3])];
  const dt = new Date(0);
  dt.setUTCFullYear(y, mo - 1, d);
  return dt.getUTCFullYear() === y && dt.getUTCMonth() === mo - 1 && dt.getUTCDate() === d;
}

export function parseProjectListQuery(sp: URLSearchParams): ProjectListQuery {
  const r = new Reader(sp, ['limit', 'cursor', 'q']);
  const q = readCommon(r);
  r.done();
  return q;
}

export function parseTaskListQuery(sp: URLSearchParams): TaskListQuery {
  const r = new Reader(sp, ['limit', 'cursor', 'q', 'project_id', 'parent_id', 'status', 'priority', 'due_from', 'due_to']);
  const base = readCommon(r);

  let projectId: string | null = null;
  if (r.has('project_id')) {
    const v = r.raw('project_id') ?? '';
    if (!UUID_V4.test(v)) r.err('project_id', 'invalid_value', 'A project_id kanonikus, kisbetűs UUIDv4.');
    else projectId = v;
  }
  let parentId: string | null = null;
  if (r.has('parent_id')) {
    const v = r.raw('parent_id') ?? '';
    if (v !== 'root' && !UUID_V4.test(v)) r.err('parent_id', 'invalid_value', 'A parent_id kanonikus UUIDv4 vagy a "root" érték.');
    else parentId = v;
  }
  let status: TaskStatus | null = null;
  if (r.has('status')) {
    const v = r.raw('status') ?? '';
    if (!(TASK_STATUSES as readonly string[]).includes(v)) r.err('status', 'invalid_value', `A status: ${TASK_STATUSES.join(', ')}.`);
    else status = v as TaskStatus;
  }
  let priority: TaskPriority | null = null;
  if (r.has('priority')) {
    const v = r.raw('priority') ?? '';
    if (!(TASK_PRIORITIES as readonly string[]).includes(v)) r.err('priority', 'invalid_value', `A priority: ${TASK_PRIORITIES.join(', ')}.`);
    else priority = v as TaskPriority;
  }
  let dueFrom: string | null = null;
  let dueTo: string | null = null;
  if (r.has('due_from')) {
    const v = r.raw('due_from') ?? '';
    if (!isRealDate(v)) r.err('due_from', 'invalid_value', 'A due_from valós naptári dátum, YYYY-MM-DD.');
    else dueFrom = v;
  }
  if (r.has('due_to')) {
    const v = r.raw('due_to') ?? '';
    if (!isRealDate(v)) r.err('due_to', 'invalid_value', 'A due_to valós naptári dátum, YYYY-MM-DD.');
    else dueTo = v;
  }
  if (dueFrom !== null && dueTo !== null && dueFrom > dueTo) r.err('due_to', 'invalid_range', 'A due_to nem lehet korábbi a due_from-nál.');

  r.done();
  return { ...base, projectId, parentId, status, priority, dueFrom, dueTo };
}

/** Detail endpoints take no query parameters (400: the contract documents no 422 for them). */
export function parseNoQuery(sp: URLSearchParams): void {
  if ([...sp.keys()].length > 0) throw problems.invalidRequest('Ez a végpont nem fogad lekérdezési paramétert.');
}

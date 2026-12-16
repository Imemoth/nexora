// Strict validation of the write bodies (ProjectCreate/Replace/Patch, TaskCreate/Replace/Patch of the OpenAPI contract).
// Pure functions: JSON value in, normalised input or a 422 with a per-field error list out. Unknown fields are refused
// (additionalProperties: false), server-owned fields get their own code, and nothing is saved when any field is invalid.
// Relational rules (does the parent exist, is the date/time pair consistent with the stored row) are the database's job.
import { UUID_V4, TASK_PRIORITIES, TASK_STATUSES } from './params.ts';
import { problems, type FieldError } from './problem.ts';

export const MAX_SORT_ORDER = 2147483647;
const READ_ONLY = new Set(['id', 'version', 'created_at', 'updated_at', 'completed_at', 'owner_id', 'change_seq', 'deleted_at', 'field_versions']);

type Parsed = { ok: true; value: unknown } | { ok: false; code: string; message: string };
interface Field { nullable?: boolean; parse(v: unknown): Parsed }
const ok = (value: unknown): Parsed => ({ ok: true, value });
const bad = (code: string, message: string): Parsed => ({ ok: false, code, message });

const text = (min: number, max: number, trim: boolean): Field => ({
  parse(v) {
    if (typeof v !== 'string') return bad('invalid_type', 'Szöveg szükséges.');
    const s = trim ? v.trim() : v;
    // UTF-16 code units, as the contract says (String#length counts exactly those).
    if (s.length < min) return bad('too_short', 'A mező nem lehet üres.');
    if (s.length > max) return bad('too_long', `Legfeljebb ${max} UTF-16 kódegység lehet.`);
    if (s.includes('\u0000')) return bad('invalid_value', 'A mező nem tartalmazhat NUL karaktert.');
    return ok(s);
  },
});
const uuid: Field = { parse: (v) => (typeof v === 'string' && UUID_V4.test(v) ? ok(v) : bad('invalid_value', 'Kanonikus, kisbetűs UUIDv4 szükséges.')) };
const oneOf = (values: readonly string[]): Field => ({
  parse: (v) => (typeof v === 'string' && values.includes(v) ? ok(v) : bad('invalid_value', `Megengedett értékek: ${values.join(', ')}.`)),
});
const sortOrder: Field = {
  parse: (v) => (typeof v === 'number' && Number.isInteger(v) && v >= 0 && v <= MAX_SORT_ORDER ? ok(v) : bad('invalid_value', `0 és ${MAX_SORT_ORDER} közötti egész szám szükséges.`)),
};
export function isRealDate(v: string): boolean {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(v);
  if (!m) return false;
  const [y, mo, d] = [Number(m[1]), Number(m[2]), Number(m[3])];
  if (y < 1) return false;
  const dt = new Date(0);
  dt.setUTCFullYear(y, mo - 1, d);
  return dt.getUTCFullYear() === y && dt.getUTCMonth() === mo - 1 && dt.getUTCDate() === d;
}
const dateField: Field = { nullable: true, parse: (v) => (typeof v === 'string' && isRealDate(v) ? ok(v) : bad('invalid_value', 'Valós naptári dátum szükséges, YYYY-MM-DD.')) };
const timeField: Field = { nullable: true, parse: (v) => (typeof v === 'string' && /^(?:[01][0-9]|2[0-3]):[0-5][0-9]$/.test(v) ? ok(v) : bad('invalid_value', 'Időpont szükséges, HH:MM (00:00–23:59).')) };

const PROJECT_FIELDS: Record<string, Field> = { name: text(1, 200, true), sort_order: sortOrder };
const TASK_FIELDS: Record<string, Field> = {
  parent_id: { ...uuid, nullable: true },
  title: text(1, 200, true),
  notes: text(0, 16000, false),
  status: oneOf(TASK_STATUSES),
  priority: oneOf(TASK_PRIORITIES),
  due_date: dateField,
  due_time: timeField,
  sort_order: sortOrder,
};

type Mode = 'create' | 'replace' | 'patch';

function run(body: unknown, fields: Record<string, Field>, required: readonly string[], extraAllowed: Record<string, Field>, mode: Mode): Record<string, unknown> {
  const errors: FieldError[] = [];
  if (typeof body !== 'object' || body === null || Array.isArray(body)) {
    throw problems.validationFailed([{ field: '$', code: 'invalid_type', message: 'A törzs JSON objektum legyen.' }]);
  }
  const input = body as Record<string, unknown>;
  const all = { ...fields, ...extraAllowed };
  const out: Record<string, unknown> = {};
  const keys = Object.keys(input);
  if (mode === 'patch' && keys.length === 0) errors.push({ field: '$', code: 'empty_patch', message: 'Legalább egy mezőt meg kell adni.' });
  for (const key of keys) {
    const spec = all[key];
    if (!spec) {
      errors.push(READ_ONLY.has(key) || (key === 'project_id' && mode !== 'create')
        ? { field: key, code: 'read_only', message: 'Ezt a mezőt nem lehet beállítani.' }
        : { field: key, code: 'unknown_field', message: 'Ismeretlen mező.' });
      continue;
    }
    const v = input[key];
    if (v === null) {
      if (spec.nullable) out[key] = null;
      else errors.push({ field: key, code: 'null_not_allowed', message: 'A mező nem lehet null.' });
      continue;
    }
    const r = spec.parse(v);
    if (r.ok) out[key] = r.value; else errors.push({ field: key, code: r.code, message: r.message });
  }
  for (const key of required) if (!(key in input)) errors.push({ field: key, code: 'required', message: 'A mező kötelező.' });
  if (errors.length > 0) throw problems.validationFailed(errors);
  return out;
}

/** A due time needs a due date, whichever way the request states them. `patchMode`: an absent date means "keep the stored one". */
function checkDue(out: Record<string, unknown>, patchMode: boolean): void {
  const time = out.due_time;
  if (typeof time !== 'string') return;
  const dateStated = 'due_date' in out;
  if (patchMode && !dateStated) return; // decided against the stored row inside the transaction
  if (out.due_date === null || out.due_date === undefined) {
    throw problems.validationFailed([{ field: 'due_time', code: 'requires_due_date', message: 'Időpont csak dátummal együtt adható meg.' }]);
  }
}

export interface ProjectInput { name?: string; sort_order?: number }
export const parseProjectCreate = (b: unknown): ProjectInput => run(b, PROJECT_FIELDS, ['name'], {}, 'create') as ProjectInput;
export const parseProjectReplace = (b: unknown): Required<ProjectInput> => run(b, PROJECT_FIELDS, ['name', 'sort_order'], {}, 'replace') as Required<ProjectInput>;
export const parseProjectPatch = (b: unknown): ProjectInput => run(b, PROJECT_FIELDS, [], {}, 'patch') as ProjectInput;

export type TaskInput = Record<string, unknown>;
const TASK_ALL = Object.keys(TASK_FIELDS);
export function parseTaskCreate(b: unknown): TaskInput {
  const out = run(b, TASK_FIELDS, ['project_id', 'title'], { project_id: uuid }, 'create');
  checkDue(out, false);
  return out;
}
export function parseTaskReplace(b: unknown): TaskInput {
  const out = run(b, TASK_FIELDS, TASK_ALL, {}, 'replace');
  checkDue(out, false);
  return out;
}
export function parseTaskPatch(b: unknown): TaskInput {
  const out = run(b, TASK_FIELDS, [], {}, 'patch');
  checkDue(out, true);
  return out;
}

/** The canonical form that an idempotency digest is computed over: fixed key order, defaults applied, no generated values. */
export function canonicalProject(i: ProjectInput): string {
  return JSON.stringify({ name: i.name, sort_order: i.sort_order ?? null });
}
export function canonicalTask(i: TaskInput): string {
  return JSON.stringify({
    project_id: i.project_id, parent_id: i.parent_id ?? null, title: i.title, notes: i.notes ?? '', status: i.status ?? 'open',
    priority: i.priority ?? 'none', due_date: i.due_date ?? null, due_time: i.due_time ?? null, sort_order: i.sort_order ?? null,
  });
}

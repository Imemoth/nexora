// The read queries. Every statement filters on the owner explicitly (RLS is the primary wall, this is the second), hides
// tombstones and trashed rows (a trashed row is as invisible to REST as a deleted one), applies the token's project allow-list, orders by (created_at DESC, id DESC) and pages by keyset.
// Timestamps leave the database as microsecond-precise UTC text so neither the cursor nor the output is truncated by a JS Date.
import type { Session } from './db.ts';
import type { CursorKey } from './cursor.ts';
import type { ProjectListQuery, TaskListQuery } from './params.ts';

const TS = (col: string) => `to_char(${col} at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"')`;
const SORT = (col: string) => `greatest(0, least(2147483647, floor(${col})))::int`;

/** "2026-12-13T14:58:13.628100Z" -> "2026-12-13T14:58:13.6281Z"; whole seconds lose the fraction. */
export function trimFraction(ts: string): string {
  return ts.replace(/\.(\d*?)0*Z$/, (_m, f: string) => (f ? `.${f}Z` : 'Z'));
}
const ts = (v: string | null): string | null => (v === null ? null : trimFraction(v));

export interface Page<T> { items: T[]; next: CursorKey | null }

class Where {
  readonly params: unknown[] = [];
  readonly clauses: string[] = [];
  add(clause: (p: string) => string, value: unknown): void {
    this.params.push(value);
    this.clauses.push(clause(`$${this.params.length}`));
  }
  raw(clause: string): void { this.clauses.push(clause); }
  p(value: unknown): string { this.params.push(value); return `$${this.params.length}`; }
}

const contains = (col: string, p: string) => `strpos(lower(${col}), lower(${p})) > 0`; // literal substring: % and _ are ordinary characters

interface ProjectRow { id: string; version: string; created_at: string; updated_at: string; name: string; sort_order: number }
export interface ProjectOut { id: string; version: string; created_at: string; updated_at: string; name: string; sort_order: number }
const projectOut = (r: ProjectRow): ProjectOut => ({ id: r.id, version: r.version, created_at: trimFraction(r.created_at), updated_at: trimFraction(r.updated_at), name: r.name, sort_order: r.sort_order });
const PROJECT_COLS = `id, version::text as version, ${TS('created_at')} as created_at, ${TS('updated_at')} as updated_at, name, ${SORT('sort_order')} as sort_order`;

interface TaskRow extends Omit<ProjectRow, 'name' | 'sort_order'> {
  project_id: string; parent_id: string | null; title: string; status: string; priority: string;
  due_date: string | null; due_time: string | null; sort_order: number; completed_at: string | null; notes?: string;
}
export interface TaskSummaryOut {
  id: string; version: string; created_at: string; updated_at: string; project_id: string; parent_id: string | null; title: string;
  status: string; priority: string; due_date: string | null; due_time: string | null; sort_order: number; completed_at: string | null;
}
export interface TaskOut extends TaskSummaryOut { notes: string }
const taskSummaryOut = (r: TaskRow): TaskSummaryOut => ({
  id: r.id, version: r.version, created_at: trimFraction(r.created_at), updated_at: trimFraction(r.updated_at), project_id: r.project_id, parent_id: r.parent_id,
  title: r.title, status: r.status, priority: r.priority, due_date: r.due_date, due_time: r.due_time, sort_order: r.sort_order, completed_at: ts(r.completed_at),
});
const TASK_COLS = `id, version::text as version, ${TS('created_at')} as created_at, ${TS('updated_at')} as updated_at, project_id, parent_id, title, status, priority,
  to_char(due_date, 'YYYY-MM-DD') as due_date, to_char(due_time, 'HH24:MI') as due_time, ${SORT('sort_order')} as sort_order, ${TS('completed_at')} as completed_at`;

function keyset(w: Where, after: CursorKey | null): void {
  if (after) {
    const a = w.p(after.createdAt);
    const b = w.p(after.id);
    w.raw(`(created_at, id) < (${a}::timestamptz, ${b}::uuid)`);
  }
}

function page<R, T extends { created_at: string; id: string }>(rows: R[], limit: number, map: (r: R) => T): Page<T> {
  const items = rows.slice(0, limit).map(map);
  const last = items.at(-1);
  return { items, next: rows.length > limit && last ? { createdAt: last.created_at, id: last.id } : null };
}

export async function listProjects(s: Session, owner: string, allow: string[] | null, q: ProjectListQuery, after: CursorKey | null): Promise<Page<ProjectOut>> {
  const w = new Where();
  w.add((p) => `owner_id = ${p}::uuid`, owner);
  w.raw('deleted_at is null and trashed_at is null');
  if (allow) w.add((p) => `id = any(${p}::uuid[])`, allow);
  if (q.q !== null) w.add((p) => contains('name', p), q.q);
  keyset(w, after);
  const limit = w.p(q.limit + 1);
  const rows = await s.query<ProjectRow>(`select ${PROJECT_COLS} from public.projects where ${w.clauses.join(' and ')} order by created_at desc, id desc limit ${limit}`, w.params);
  return page(rows, q.limit, projectOut);
}

export async function getProject(s: Session, owner: string, allow: string[] | null, id: string): Promise<ProjectOut | null> {
  const w = new Where();
  w.add((p) => `owner_id = ${p}::uuid`, owner);
  w.add((p) => `id = ${p}::uuid`, id);
  w.raw('deleted_at is null and trashed_at is null');
  if (allow) w.add((p) => `id = any(${p}::uuid[])`, allow);
  const rows = await s.query<ProjectRow>(`select ${PROJECT_COLS} from public.projects where ${w.clauses.join(' and ')}`, w.params);
  return rows[0] ? projectOut(rows[0]) : null;
}

export async function listTasks(s: Session, owner: string, allow: string[] | null, q: TaskListQuery, after: CursorKey | null): Promise<Page<TaskSummaryOut>> {
  const w = new Where();
  w.add((p) => `owner_id = ${p}::uuid`, owner);
  w.raw('deleted_at is null and trashed_at is null');
  if (allow) w.add((p) => `project_id = any(${p}::uuid[])`, allow);
  if (q.projectId) w.add((p) => `project_id = ${p}::uuid`, q.projectId);
  if (q.parentId === 'root') w.raw('parent_id is null');
  else if (q.parentId) w.add((p) => `parent_id = ${p}::uuid`, q.parentId);
  if (q.status) w.add((p) => `status = ${p}`, q.status);
  else w.raw(`status <> 'archived'`);
  if (q.priority) w.add((p) => `priority = ${p}`, q.priority);
  if (q.dueFrom) w.add((p) => `due_date >= ${p}::date`, q.dueFrom);
  if (q.dueTo) w.add((p) => `due_date <= ${p}::date`, q.dueTo);
  if (q.q !== null) w.add((p) => contains('title', p), q.q);
  keyset(w, after);
  const limit = w.p(q.limit + 1);
  const rows = await s.query<TaskRow>(`select ${TASK_COLS} from public.tasks where ${w.clauses.join(' and ')} order by created_at desc, id desc limit ${limit}`, w.params);
  return page(rows, q.limit, taskSummaryOut);
}

export async function getTask(s: Session, owner: string, allow: string[] | null, id: string): Promise<TaskOut | null> {
  const w = new Where();
  w.add((p) => `owner_id = ${p}::uuid`, owner);
  w.add((p) => `id = ${p}::uuid`, id);
  w.raw('deleted_at is null and trashed_at is null');
  if (allow) w.add((p) => `project_id = any(${p}::uuid[])`, allow);
  const rows = await s.query<TaskRow>(`select ${TASK_COLS}, notes from public.tasks where ${w.clauses.join(' and ')}`, w.params);
  const r = rows[0];
  return r ? { ...taskSummaryOut(r), notes: r.notes ?? '' } : null;
}

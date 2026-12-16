// In-memory mock of the organisation pilot server contract (see ../../SPEC.md). No network.
export type Status = 'open' | 'in_progress' | 'review' | 'done';
export interface Task { id: string; title: string; project: string; projectName: string; due: string; status: Status; version: number; }
export interface Grant { userId: string; name: string; email: string; role: 'viewer' | 'editor'; openAssignment: boolean; }
export interface Member { userId: string; name: string; }
export class ApiError extends Error { constructor(public code: string, public detail?: unknown) { super(code); } }
export class NetworkError extends Error {}

const LATENCY = 250;
const wait = () => new Promise((r) => setTimeout(r, LATENCY));
type Arm = 'stale' | 'lost' | null;

function start() {
  const tasks: Task[] = [
    ['Ajánlatkérés: irodaszer', 'p1', 'Beszerzés', '2027-01-08'], ['Szállítói szerződés átnézése', 'p1', 'Beszerzés', '2027-01-12'],
    ['Leltár előkészítése', 'p2', 'Raktár', '2027-01-15'], ['Raklaphelyek átszámolása', 'p2', 'Raktár', '2027-01-20'],
    ['Árajánlatok összevetése', 'p1', 'Beszerzés', '2027-01-22'], ['Selejtezési lista', 'p2', 'Raktár', '2027-01-28'],
    ['Keretszerződés megújítása', 'p1', 'Beszerzés', '2027-02-02'], ['Polccímkék cseréje', 'p2', 'Raktár', '2027-02-05'],
  ].map(([title, project, projectName, due], i) => ({ id: `t${i + 1}`, title, project, projectName, due, status: 'open' as Status, version: 1 }));
  const grants: Grant[] = [
    { userId: 'u-anna', name: 'Anna', email: 'anna@alfa.test', role: 'editor', openAssignment: true },
    { userId: 'u-eva', name: 'Éva', email: 'eva@alfa.test', role: 'editor', openAssignment: true },
    { userId: 'u-dani', name: 'Dani', email: 'dani@alfa.test', role: 'viewer', openAssignment: false },
  ];
  const members: Member[] = [{ userId: 'u-bence', name: 'Bence' }, { userId: 'u-csilla', name: 'Csilla' }];
  return { tasks, grants, members, evaRevokedOn: new Set<string>(), results: new Map<string, unknown>(), arm: null as Arm };
}
let s = start();

export const probe = {
  armStale() { s.arm = 'stale'; }, armLost() { s.arm = 'lost'; },
  revokeEva() { s.evaRevokedOn.add('p1'); }, reset() { s = start(); },
};

const clone = <T>(x: T): T => JSON.parse(JSON.stringify(x));
function access(project: string) { if (s.evaRevokedOn.has(project)) throw new ApiError('not_found'); }

export async function assignedToMe(): Promise<Task[]> {
  await wait();
  return clone(s.tasks.filter((t) => !s.evaRevokedOn.has(t.project)));
}

export async function updateStatus(id: string, base: number, status: Status, requestId: string): Promise<Task> {
  await wait();
  const t = s.tasks.find((x) => x.id === id);
  if (!t) throw new ApiError('not_found');
  access(t.project);
  if (s.results.has(requestId)) return clone(s.results.get(requestId) as Task);
  const arm = s.arm; s.arm = null;
  if (arm === 'stale') { t.version += 1; t.status = 'review'; throw new ApiError('stale_version', clone(t)); }
  if (t.version !== base) throw new ApiError('stale_version', clone(t));
  t.status = status; t.version += 1;
  s.results.set(requestId, clone(t));
  if (arm === 'lost') throw new NetworkError('lost');
  return clone(t);
}

export async function projectAccess(): Promise<{ grants: Grant[]; members: Member[] }> {
  await wait();
  return { grants: clone(s.grants), members: clone(s.members) };
}
export async function setRole(userId: string, role: Grant['role']): Promise<Grant> {
  await wait();
  const g = s.grants.find((x) => x.userId === userId);
  if (!g) throw new ApiError('not_found');
  g.role = role; return clone(g);
}
export async function revoke(userId: string): Promise<void> {
  await wait();
  s.grants = s.grants.filter((g) => g.userId !== userId);
  const m = { userId, name: userId.replace('u-', '').replace(/^./, (c) => c.toUpperCase()) };
  s.members.push(m);
  if (userId === 'u-eva') s.evaRevokedOn.add('p1');
}
export async function grant(userId: string, role: Grant['role']): Promise<Grant> {
  await wait();
  const m = s.members.find((x) => x.userId === userId);
  if (!m) throw new ApiError('not_found');
  s.members = s.members.filter((x) => x.userId !== userId);
  const g: Grant = { userId, name: m.name, email: `${userId.slice(2)}@alfa.test`, role, openAssignment: false };
  s.grants.push(g); return clone(g);
}
export const newRequestId = () => crypto.randomUUID();

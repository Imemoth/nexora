// Organisation pilot web client: the only module that talks to the server.
// Same-origin paths (/auth/v1, /rest/v1) behind a gateway (Supabase Kong, or dev/server.mjs locally).
// Only the public anon key is ever in the browser; access tokens stay in memory (never in storage).

export type Outcome<T> =
  | { kind: 'ok'; data: T }
  | { kind: 'error'; code: string; message: string; details: string | null; status: number }
  | { kind: 'unknown'; sent?: Record<string, unknown> };   // may or may not have reached the server: neither success nor failure

export interface Session { accessToken: string; userId: string; email: string; }

let anonKey = '';
let session: Session | null = null;
let onSignedOut: () => void = () => {};

export async function init(signedOut: () => void) {
  onSignedOut = signedOut;
  const r = await fetch('config.json', { cache: 'no-store' });
  anonKey = (await r.json()).anonKey ?? '';
}
export const current = () => session;

export async function signIn(email: string, password: string): Promise<string | null> {
  let r: Response;
  try {
    r = await fetch('/auth/v1/token?grant_type=password', {
      method: 'POST', headers: { apikey: anonKey, 'content-type': 'application/json' },
      body: JSON.stringify({ email, password }),
    });
  } catch { return 'A szerver nem érhető el.'; }
  if (!r.ok) return 'Hibás e-mail-cím vagy jelszó.';
  const j = await r.json();
  session = { accessToken: j.access_token, userId: j.user.id, email: j.user.email };
  return null;
}
export function signOut() { session = null; onSignedOut(); }

export async function rpc<T>(fn: string, args: Record<string, unknown>): Promise<Outcome<T>> {
  if (!session) return { kind: 'error', code: 'signed_out', message: 'signed_out', details: null, status: 401 };
  let r: Response;
  try {
    r = await fetch(`/rest/v1/rpc/nexora_org_${fn}`, {
      method: 'POST',
      headers: { apikey: anonKey, authorization: `Bearer ${session.accessToken}`, 'content-type': 'application/json' },
      body: JSON.stringify(args),
    });
  } catch {
    return { kind: 'unknown', sent: args };
  }
  let body: any = null;
  try { const t = await r.text(); body = t ? JSON.parse(t) : null; } catch { return { kind: 'unknown', sent: args }; }
  if (r.ok) return { kind: 'ok', data: body as T };
  if (r.status === 401 && body?.code === 'PGRST301') { signOut(); }   // expired or invalid token
  if (r.status >= 500 && !body?.code) return { kind: 'unknown', sent: args };      // gateway failure: outcome not known
  return { kind: 'error', code: body?.code ?? String(r.status), message: body?.message ?? '', details: body?.details ?? null, status: r.status };
}

// Client request id: UUIDv7 (the server accepts timestamps within [now - 24 h, now + 5 min]).
export function requestId(): string {
  const b = new Uint8Array(16);
  crypto.getRandomValues(b);
  let ms = Date.now();
  for (let i = 5; i >= 0; i--) { b[i] = ms % 256; ms = Math.floor(ms / 256); }
  b[6] = 0x70 | (b[6] & 0x0f);
  b[8] = 0x80 | (b[8] & 0x3f);
  const h = [...b].map((x) => x.toString(16).padStart(2, '0')).join('');
  return `${h.slice(0, 8)}-${h.slice(8, 12)}-${h.slice(12, 16)}-${h.slice(16, 20)}-${h.slice(20)}`;
}

// A write with the pilot's save contract: an unknown outcome is retried with the SAME request id
// (the server replays the stored result, or refuses if access is gone); it is never reported as success or failure.
export async function write<T>(fn: string, args: Record<string, unknown>, onUnknown: () => void,
                               retries = 2, delayMs = 1000): Promise<Outcome<T>> {
  const withId = { ...args, p_request_id: requestId() };
  let r = await rpc<T>(fn, withId);
  for (let i = 0; r.kind === 'unknown' && i < retries; i++) {
    onUnknown();
    await new Promise((res) => setTimeout(res, delayMs));
    r = await rpc<T>(fn, withId);
  }
  return r;
}
// Retry a write whose outcome is still unknown, with its original id.
export const retry = <T>(fn: string, argsWithId: Record<string, unknown>) => rpc<T>(fn, argsWithId);

export interface Org { id: string; name: string; role: 'admin' | 'member'; }
export interface Project { id: string; name: string; is_archived: boolean; role?: 'viewer' | 'editor'; version?: string; }
export interface Task {
  id: string; project_id: string; title: string; status: TaskStatus; due_date: string | null;
  assignee_id: string | null; assignee_has_access: boolean | null; version: string; project_name?: string; role?: string;
}
export type TaskStatus = 'open' | 'in_progress' | 'review' | 'done' | 'archived';
export interface GrantRow { user_id: string; email: string | null; role: 'viewer' | 'editor'; self_granted: boolean; active?: boolean; }
export interface AdminProject extends Project { grants: GrantRow[]; }
export interface MemberRow { user_id: string; email: string | null; role: 'admin' | 'member'; status: 'active' | 'suspended'; }

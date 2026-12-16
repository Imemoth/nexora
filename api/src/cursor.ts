// Opaque, signed, time-limited list cursors. The cursor pins the sort key of the last row, the route, the identity and
// authorization context (hashed) and the filters, so it cannot be replayed against another listing or by another caller.
// It is not a change feed and not the desktop sync cursor.
import { createHash, createHmac, timingSafeEqual } from 'node:crypto';
import { problems } from './problem.ts';
import { UUID_V4 } from './params.ts';

export interface CursorContext { route: 'projects' | 'tasks'; subject: string; filters: string }
export interface CursorKey { createdAt: string; id: string }

const MAX_LENGTH = 4096;
const TTL_MS = 24 * 3600 * 1000;
const TS = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{1,6})?Z$/;

const digest = (s: string): string => createHash('sha256').update(s).digest('base64url').slice(0, 22);

export function createCursorCodec(secret: string, now: () => number) {
  if (secret.length < 32) throw new Error('the cursor secret must be at least 32 characters');
  const sign = (payloadB64: string): Buffer => createHmac('sha256', secret).update(payloadB64).digest();

  return {
    encode(ctx: CursorContext, key: CursorKey): string {
      const payload = Buffer.from(JSON.stringify({ v: 1, r: ctx.route, c: digest(ctx.subject), f: digest(ctx.filters), k: [key.createdAt, key.id], e: now() + TTL_MS })).toString('base64url');
      return `${payload}.${sign(payload).toString('base64url')}`;
    },

    decode(token: string, ctx: CursorContext): CursorKey {
      try {
        if (token.length < 1 || token.length > MAX_LENGTH) throw 0;
        const parts = token.split('.');
        if (parts.length !== 2 || !parts[0] || !parts[1]) throw 0;
        const [payloadB64, sigB64] = parts as [string, string];
        const given = Buffer.from(sigB64, 'base64url');
        const want = sign(payloadB64);
        if (given.length !== want.length || !timingSafeEqual(given, want)) throw 0;
        const p = JSON.parse(Buffer.from(payloadB64, 'base64url').toString('utf8')) as Record<string, unknown>;
        const k = p.k;
        if (p.v !== 1 || typeof p.e !== 'number' || now() >= p.e) throw 0;
        if (p.r !== ctx.route || p.c !== digest(ctx.subject) || p.f !== digest(ctx.filters)) throw 0;
        if (!Array.isArray(k) || k.length !== 2 || typeof k[0] !== 'string' || typeof k[1] !== 'string') throw 0;
        if (!TS.test(k[0]) || !UUID_V4.test(k[1])) throw 0;
        return { createdAt: k[0], id: k[1] };
      } catch {
        throw problems.invalidCursor();
      }
    },
  };
}

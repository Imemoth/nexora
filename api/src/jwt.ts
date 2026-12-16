// Verification of a Supabase Auth user JWT (HS256, shared secret). Fail-closed: anything unexpected is invalid.
// Only top-level claims are trusted; user_metadata / app_metadata are never read. Asymmetric (JWKS) signing keys are a
// later extension and are NOT accepted here.
import { createHmac, timingSafeEqual } from 'node:crypto';

export class InvalidTokenError extends Error {
  constructor(reason: string) {
    super(reason);
    this.name = 'InvalidTokenError';
  }
}

export interface JwtOptions { secret: string; issuer: string; now: () => number }

const LEEWAY_MS = 5000;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;

function parseJson(b64: string): Record<string, unknown> {
  const v: unknown = JSON.parse(Buffer.from(b64, 'base64url').toString('utf8'));
  if (v === null || typeof v !== 'object' || Array.isArray(v)) throw new InvalidTokenError('not an object');
  return v as Record<string, unknown>;
}

export function verifyJwt(token: string, opts: JwtOptions): { sub: string } {
  try {
    const parts = token.split('.');
    if (parts.length !== 3 || parts.some((p) => p === '')) throw new InvalidTokenError('shape');
    const [h, p, s] = parts as [string, string, string];
    if (parseJson(h).alg !== 'HS256') throw new InvalidTokenError('alg');
    const want = createHmac('sha256', opts.secret).update(`${h}.${p}`).digest();
    const given = Buffer.from(s, 'base64url');
    if (given.length !== want.length || !timingSafeEqual(given, want)) throw new InvalidTokenError('signature');

    const c = parseJson(p);
    const now = opts.now();
    if (typeof c.exp !== 'number' || c.exp * 1000 + LEEWAY_MS <= now) throw new InvalidTokenError('exp');
    if (c.nbf !== undefined && (typeof c.nbf !== 'number' || c.nbf * 1000 - LEEWAY_MS > now)) throw new InvalidTokenError('nbf');
    if (c.iss !== opts.issuer) throw new InvalidTokenError('iss');
    const aud = c.aud;
    if (!(aud === 'authenticated' || (Array.isArray(aud) && aud.includes('authenticated')))) throw new InvalidTokenError('aud');
    if (c.role !== 'authenticated') throw new InvalidTokenError('role');
    if (c.is_anonymous === true) throw new InvalidTokenError('anonymous');
    if (typeof c.sub !== 'string' || !UUID.test(c.sub)) throw new InvalidTokenError('sub');
    return { sub: c.sub };
  } catch (e) {
    throw e instanceof InvalidTokenError ? e : new InvalidTokenError('malformed');
  }
}

import { createHmac } from 'node:crypto';

export const TEST_JWT_SECRET = 'integration-jwt-secret-0123456789abcdefghijkl';
export const TEST_JWT_ISSUER = 'http://127.0.0.1:54321/auth/v1';

export function signJwt(claims: Record<string, unknown>, opts: { secret?: string; nowMs?: number } = {}): string {
  const now = Math.floor((opts.nowMs ?? Date.now()) / 1000);
  const b64 = (o: unknown) => Buffer.from(JSON.stringify(o)).toString('base64url');
  const payload = { role: 'authenticated', aud: 'authenticated', iss: TEST_JWT_ISSUER, iat: now, exp: now + 3600, ...claims };
  const body = `${b64({ alg: 'HS256', typ: 'JWT' })}.${b64(payload)}`;
  return `${body}.${createHmac('sha256', opts.secret ?? TEST_JWT_SECRET).update(body).digest('base64url')}`;
}

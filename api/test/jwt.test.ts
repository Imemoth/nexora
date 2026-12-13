import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createHmac } from 'node:crypto';
import { verifyJwt } from '../src/jwt.ts';

const SECRET = 'jwt-secret-for-tests-0123456789abcdefghij';
const ISS = 'http://127.0.0.1:54321/auth/v1';
const SUB = '8d273b21-cf69-4f3e-b976-e68618c3615c';
const NOW = 1_800_000_000_000;
const opts = { secret: SECRET, issuer: ISS, now: () => NOW };

const b64 = (o: unknown) => Buffer.from(JSON.stringify(o)).toString('base64url');
function sign(payload: Record<string, unknown>, header: Record<string, unknown> = { alg: 'HS256', typ: 'JWT' }, secret = SECRET): string {
  const body = `${b64(header)}.${b64(payload)}`;
  return `${body}.${createHmac('sha256', secret).update(body).digest('base64url')}`;
}
const good = { sub: SUB, role: 'authenticated', aud: 'authenticated', iss: ISS, exp: NOW / 1000 + 600, iat: NOW / 1000 - 10 };

test('a valid Supabase-style user JWT yields the subject', () => {
  assert.deepEqual(verifyJwt(sign(good), opts), { sub: SUB });
});

test('aud may be an array that contains authenticated', () => {
  assert.equal(verifyJwt(sign({ ...good, aud: ['x', 'authenticated'] }), opts).sub, SUB);
});

const bad: Array<[string, () => string]> = [
  ['wrong secret', () => sign(good, undefined, 'x'.repeat(40))],
  ['alg none', () => `${b64({ alg: 'none', typ: 'JWT' })}.${b64(good)}.`],
  ['alg HS512', () => sign(good, { alg: 'HS512', typ: 'JWT' })],
  ['alg RS256 with a symmetric signature', () => sign(good, { alg: 'RS256', typ: 'JWT' })],
  ['expired', () => sign({ ...good, exp: NOW / 1000 - 6 })],
  ['no exp', () => sign({ ...good, exp: undefined })],
  ['not yet valid', () => sign({ ...good, nbf: NOW / 1000 + 60 })],
  ['wrong issuer', () => sign({ ...good, iss: 'http://evil.example/auth/v1' })],
  ['wrong audience', () => sign({ ...good, aud: 'service' })],
  ['service_role', () => sign({ ...good, role: 'service_role' })],
  ['anon role', () => sign({ ...good, role: 'anon' })],
  ['anonymous user', () => sign({ ...good, is_anonymous: true })],
  ['non-uuid subject', () => sign({ ...good, sub: 'admin' })],
  ['uppercase subject', () => sign({ ...good, sub: SUB.toUpperCase() })],
  ['missing subject', () => sign({ ...good, sub: undefined })],
  ['garbage', () => 'not.a.jwt'],
  ['two parts', () => 'aaa.bbb'],
  ['four parts', () => `${sign(good)}.x`],
  ['empty', () => ''],
];
for (const [name, make] of bad) {
  test(`rejects: ${name}`, () => {
    assert.throws(() => verifyJwt(make(), opts), (e: Error) => e.name === 'InvalidTokenError');
  });
}

test('a 5 second clock leeway is tolerated for exp but not more', () => {
  assert.equal(verifyJwt(sign({ ...good, exp: NOW / 1000 - 4 }), opts).sub, SUB);
});

test('user_metadata and app_metadata never change the subject or role', () => {
  const t = sign({ ...good, user_metadata: { sub: 'bbbbbbbb-0000-4000-8000-000000000001', role: 'service_role', is_anonymous: false }, app_metadata: { role: 'service_role' } });
  assert.equal(verifyJwt(t, opts).sub, SUB);
});

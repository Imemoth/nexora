import { test } from 'node:test';
import assert from 'node:assert/strict';
import { ApiError } from '../src/problem.ts';
import { createCursorCodec } from '../src/cursor.ts';

const SECRET = 'cursor-secret-for-tests-0123456789abcdef';
const ctx = { route: 'tasks' as const, subject: 'subj-A', filters: 'status=open' };
const key = { createdAt: '2026-12-13T07:00:00.123456Z', id: '8d273b21-cf69-4f3e-b976-e68618c3615c' };

function rejected(fn: () => unknown): void {
  try { fn(); } catch (e) {
    assert.ok(e instanceof ApiError);
    assert.equal(e.status, 400);
    assert.equal(e.code, 'invalid_cursor');
    return;
  }
  assert.fail('expected invalid_cursor');
}

test('a cursor round-trips the last sort key exactly (microsecond precision kept)', () => {
  const c = createCursorCodec(SECRET, () => 1_000_000);
  assert.deepEqual(c.decode(c.encode(ctx, key), ctx), key);
});

test('the cursor is opaque, URL-safe and within the contract length', () => {
  const c = createCursorCodec(SECRET, () => 1_000_000);
  const t = c.encode(ctx, key);
  assert.match(t, /^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/);
  assert.ok(t.length >= 1 && t.length <= 4096);
  assert.ok(!t.includes('8d273b21'), 'the id must not be readable in the cursor');
});

test('a tampered payload or signature is rejected', () => {
  const c = createCursorCodec(SECRET, () => 1_000_000);
  const [p, s] = c.encode(ctx, key).split('.') as [string, string];
  const forged = Buffer.from(JSON.stringify({ v: 1, r: 'tasks', c: ctx.subject, f: ctx.filters, k: ['2000-01-01T00:00:00Z', key.id], e: 9_999_999_999 })).toString('base64url');
  rejected(() => c.decode(`${forged}.${s}`, ctx));
  rejected(() => c.decode(`${p}.${s.slice(0, -2)}AA`, ctx));
  rejected(() => c.decode(`${p}.`, ctx));
  rejected(() => c.decode(p, ctx));
  rejected(() => c.decode('', ctx));
  rejected(() => c.decode('a.b.c', ctx));
  rejected(() => c.decode('x'.repeat(5000), ctx));
});

test('a cursor signed with another secret is rejected', () => {
  const other = createCursorCodec('another-secret-for-tests-0123456789abcd', () => 1_000_000);
  const c = createCursorCodec(SECRET, () => 1_000_000);
  rejected(() => c.decode(other.encode(ctx, key), ctx));
});

test('a cursor is valid for 24 hours and not a second longer', () => {
  let now = 1_000_000;
  const c = createCursorCodec(SECRET, () => now);
  const t = c.encode(ctx, key);
  now += 24 * 3600 * 1000 - 1;
  assert.deepEqual(c.decode(t, ctx), key);
  now += 1;
  rejected(() => c.decode(t, ctx));
});

test('a cursor only works for the route, identity context and filters it was issued for', () => {
  const c = createCursorCodec(SECRET, () => 1_000_000);
  const t = c.encode(ctx, key);
  rejected(() => c.decode(t, { ...ctx, route: 'projects' }));
  rejected(() => c.decode(t, { ...ctx, subject: 'subj-B' }));
  rejected(() => c.decode(t, { ...ctx, filters: 'status=done' }));
});

test('a secret shorter than 32 characters is refused at construction', () => {
  assert.throws(() => createCursorCodec('short', () => 0));
});

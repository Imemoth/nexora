import { test } from 'node:test';
import assert from 'node:assert/strict';
import { FixedWindowLimiter } from '../src/limiter.ts';

test('exactly `limit` hits pass per window, the next one is refused with the seconds left', () => {
  let now = 0;
  const l = new FixedWindowLimiter(3, 60_000, () => now);
  for (let i = 0; i < 3; i++) assert.equal(l.hit('k').allowed, true);
  now = 10_000;
  const r = l.hit('k');
  assert.equal(r.allowed, false);
  assert.equal(r.retryAfterSeconds, 50);
});

test('the window resets, and keys are independent', () => {
  let now = 0;
  const l = new FixedWindowLimiter(1, 60_000, () => now);
  assert.equal(l.hit('a').allowed, true);
  assert.equal(l.hit('b').allowed, true);
  assert.equal(l.hit('a').allowed, false);
  now = 60_000;
  assert.equal(l.hit('a').allowed, true);
});

test('retry-after is at least 1 second and expired keys are pruned', () => {
  let now = 0;
  const l = new FixedWindowLimiter(1, 1_000, () => now, 4);
  l.hit('a'); now = 999;
  assert.equal(l.hit('a').retryAfterSeconds, 1);
  for (let i = 0; i < 10; i++) { now += 1_000; l.hit(`k${i}`); }
  assert.ok(l.size() <= 5, `size ${l.size()}`);
});

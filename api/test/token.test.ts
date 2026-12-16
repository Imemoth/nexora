import { test } from 'node:test';
import assert from 'node:assert/strict';
import { generateToken, hashToken, looksLikeNexoraToken } from '../src/token.ts';

test('a generated token has the nxr_ prefix, 256 bits of entropy and a matching SHA-256 digest', () => {
  const { token, hash } = generateToken();
  assert.match(token, /^nxr_[A-Za-z0-9_-]{43}$/);
  assert.equal(hash.length, 32);
  assert.deepEqual(hashToken(token), hash);
});

test('two generated tokens differ and hashing is deterministic', () => {
  const a = generateToken(); const b = generateToken();
  assert.notEqual(a.token, b.token);
  assert.notDeepEqual(a.hash, b.hash);
  assert.deepEqual(hashToken('nxr_x'), hashToken('nxr_x'));
});

test('tokens are told apart from JWTs by prefix only', () => {
  assert.equal(looksLikeNexoraToken('nxr_abc'), true);
  assert.equal(looksLikeNexoraToken('eyJhbGciOiJIUzI1NiJ9.e30.x'), false);
  assert.equal(looksLikeNexoraToken(''), false);
});

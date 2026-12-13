// Nexora integration tokens: `nxr_` + 256 random bits. Only the SHA-256 digest is ever stored (nexora_rest.tokens). The
// plaintext exists once, in the admin helper's output; the API never logs it.
import { createHash, randomBytes } from 'node:crypto';

const PREFIX = 'nxr_';

export function hashToken(token: string): Buffer {
  return createHash('sha256').update(token, 'utf8').digest();
}

export function generateToken(): { token: string; hash: Buffer } {
  const token = PREFIX + randomBytes(32).toString('base64url');
  return { token, hash: hashToken(token) };
}

export function looksLikeNexoraToken(bearer: string): boolean {
  return bearer.startsWith(PREFIX);
}

// Runtime configuration. Everything comes from the environment; secrets are never defaulted, never printed and never put in an
// error message. A missing or too-short secret stops the process at start (fail fast), it does not weaken a check.

export interface RateConfig {
  readPerClientPerMinute: number;
  readPerOwnerPerMinute: number;
  writePerClientPerMinute: number;
  writePerOwnerPerMinute: number;
  preflightPerAddressPerMinute: number;
  authFailuresPerAddressPerMinute: number;
}

export interface ApiConfig {
  /** Supabase Auth HS256 secret + issuer for user JWTs. null = user JWTs are refused (Nexora tokens still work). */
  jwt: { secret: string; issuer: string } | null;
  cursorSecret: string;
  logSecret: string;
  allowedOrigins: string[];
  rate: RateConfig;
  statementTimeoutMs: number;
}

export interface RuntimeConfig { api: ApiConfig; databaseUrl: string; host: string; port: number }

const MIN_SECRET = 32;

function secret(env: Record<string, string | undefined>, name: string): string {
  const v = env[name];
  if (!v || v.length < MIN_SECRET) throw new Error(`${name} must be set to a random value of at least ${MIN_SECRET} characters`);
  return v;
}

function int(env: Record<string, string | undefined>, name: string, fallback: number, min: number, max: number): number {
  const raw = env[name];
  if (raw === undefined || raw === '') return fallback;
  if (!/^[0-9]{1,9}$/.test(raw) || Number(raw) < min || Number(raw) > max) throw new Error(`${name} must be an integer between ${min} and ${max}`);
  return Number(raw);
}

export function loadConfig(env: Record<string, string | undefined>): RuntimeConfig {
  const databaseUrl = env.NEXORA_API_DATABASE_URL;
  if (!databaseUrl) throw new Error('NEXORA_API_DATABASE_URL is required (the nexora_api role connection string)');
  const origins = (env.NEXORA_API_ALLOWED_ORIGINS ?? '').split(',').map((s) => s.trim()).filter(Boolean);
  for (const o of origins) if (o === '*' || !/^https?:\/\/[^/\s]+$/.test(o)) throw new Error('NEXORA_API_ALLOWED_ORIGINS must be exact origins (scheme://host[:port]), never "*"');
  const jwtSecret = env.NEXORA_API_JWT_SECRET;
  return {
    databaseUrl,
    host: env.NEXORA_API_HOST ?? '127.0.0.1',
    port: int(env, 'NEXORA_API_PORT', 8787, 1, 65535),
    api: {
      jwt: jwtSecret ? { secret: secret(env, 'NEXORA_API_JWT_SECRET'), issuer: env.NEXORA_API_JWT_ISSUER ?? (() => { throw new Error('NEXORA_API_JWT_ISSUER is required with NEXORA_API_JWT_SECRET'); })() } : null,
      cursorSecret: secret(env, 'NEXORA_API_CURSOR_SECRET'),
      logSecret: secret(env, 'NEXORA_API_LOG_SECRET'),
      allowedOrigins: origins,
      statementTimeoutMs: int(env, 'NEXORA_API_STATEMENT_TIMEOUT_MS', 5000, 100, 60000),
      rate: {
        readPerClientPerMinute: int(env, 'NEXORA_API_READS_PER_CLIENT_PER_MIN', 120, 1, 1_000_000),
        readPerOwnerPerMinute: int(env, 'NEXORA_API_READS_PER_OWNER_PER_MIN', 240, 1, 1_000_000),
        writePerClientPerMinute: int(env, 'NEXORA_API_WRITES_PER_CLIENT_PER_MIN', 30, 1, 1_000_000),
        writePerOwnerPerMinute: int(env, 'NEXORA_API_WRITES_PER_OWNER_PER_MIN', 60, 1, 1_000_000),
        preflightPerAddressPerMinute: int(env, 'NEXORA_API_PREFLIGHT_PER_ADDRESS_PER_MIN', 120, 1, 1_000_000),
        authFailuresPerAddressPerMinute: int(env, 'NEXORA_API_AUTH_FAILURES_PER_ADDRESS_PER_MIN', 30, 1, 1_000_000),
      },
    },
  };
}

// RFC 9457 problem details (application/problem+json). The `code` is the stable, machine-readable part; the Hungarian
// title/detail may be reworded. Details never contain tokens, bodies, notes or internal error text.

export interface FieldError { field: string; code: string; message: string }

export class ApiError extends Error {
  readonly status: number;
  readonly code: string;
  readonly title: string;
  readonly detail: string;
  readonly errors: FieldError[] | undefined;
  readonly headers: Record<string, string>;

  constructor(status: number, code: string, title: string, detail: string, opts: { errors?: FieldError[]; headers?: Record<string, string> } = {}) {
    super(`${status} ${code}`);
    this.name = 'ApiError';
    this.status = status;
    this.code = code;
    this.title = title;
    this.detail = detail;
    this.errors = opts.errors;
    this.headers = opts.headers ?? {};
  }
}

export function problemBody(err: ApiError, requestId: string): Record<string, unknown> {
  return {
    type: `urn:nexora:problem:${err.code.replaceAll('_', '-')}`,
    title: err.title,
    status: err.status,
    detail: err.detail,
    code: err.code,
    request_id: requestId,
    ...(err.errors ? { errors: err.errors } : {}),
  };
}

export const problems = {
  invalidRequest: (detail: string) => new ApiError(400, 'invalid_request', 'Érvénytelen kérés', detail),
  invalidCursor: () => new ApiError(400, 'invalid_cursor', 'Érvénytelen kurzor', 'A kurzor hibás, lejárt vagy nem ehhez a kéréshez készült. Kezdd újra az első oldaltól.'),
  invalidId: (field: string) =>
    new ApiError(400, 'invalid_id', 'Érvénytelen azonosító', `A(z) ${field} nem kanonikus, kisbetűs UUIDv4.`),
  authenticationRequired: () =>
    new ApiError(401, 'authentication_required', 'Hitelesítés szükséges', 'Add meg az Authorization: Bearer <token> fejlécet.', {
      headers: { 'WWW-Authenticate': 'Bearer realm="nexora"' },
    }),
  invalidToken: () =>
    new ApiError(401, 'invalid_token', 'Érvénytelen hozzáférés', 'A token hiányzó, érvénytelen, lejárt vagy visszavont.', {
      headers: { 'WWW-Authenticate': 'Bearer realm="nexora", error="invalid_token"' },
    }),
  insufficientScope: (required: readonly string[]) =>
    new ApiError(403, 'insufficient_scope', 'Hiányzó jogosultság', `A művelethez szükséges scope: ${required.join(', ')}.`),
  originNotAllowed: () => new ApiError(403, 'origin_not_allowed', 'Nem engedélyezett eredet', 'Ez az eredet nem hívhatja az API-t böngészőből.'),
  notFound: () => new ApiError(404, 'not_found', 'Nem található', 'Nincs elérhető erőforrás ezen az azonosítón.'),
  routeNotFound: () => new ApiError(404, 'route_not_found', 'Nem található', 'Ismeretlen útvonal.'),
  methodNotAllowed: (allow: string) =>
    new ApiError(405, 'method_not_allowed', 'A metódus nem támogatott', 'Az útvonal ezt a metódust nem támogatja.', { headers: { Allow: allow } }),
  validationFailed: (errors: FieldError[]) =>
    new ApiError(422, 'validation_failed', 'Érvénytelen mezők', 'A kérelem egy vagy több mezője érvénytelen.', { errors }),
  invalidIdempotencyKey: (detail: string) => new ApiError(400, 'invalid_idempotency_key', 'Érvénytelen idempotenciakulcs', detail),
  invalidPrecondition: (detail: string) => new ApiError(400, 'invalid_precondition', 'Érvénytelen előfeltétel', detail),
  preconditionRequired: () =>
    new ApiError(428, 'precondition_required', 'Előfeltétel szükséges', 'Add meg az If-Match fejlécet a művelet előtt kiolvasott ETag-gel.'),
  staleVersion: () => new ApiError(412, 'stale_version', 'Elavult verzió', 'Az erőforrás közben megváltozott. Olvasd ki újra, és próbáld az aktuális ETag-gel.'),
  payloadTooLarge: () => new ApiError(413, 'payload_too_large', 'Túl nagy kérés', 'A kérés törzse legfeljebb 64 KiB lehet.'),
  unsupportedMediaType: () => new ApiError(415, 'unsupported_media_type', 'Nem támogatott tartalomtípus', 'A Content-Type legyen application/json.'),
  idempotencyConflict: () =>
    new ApiError(409, 'idempotency_conflict', 'Idempotenciaütközés', 'Ez a kulcs már más tartalmú kéréshez tartozik. Új kéréshez új kulcs kell.'),
  resourceNotEmpty: () => new ApiError(409, 'resource_not_empty', 'Az erőforrás nem üres', 'Előbb töröld vagy helyezd át a benne lévő élő elemeket.'),
  lastProject: () => new ApiError(409, 'last_project', 'Utolsó projekt', 'A fiók utolsó élő projektje nem törölhető.'),
  blockedByConflict: () =>
    new ApiError(409, 'blocked_by_conflict', 'Feloldatlan szinkronütközés', 'Az erőforráshoz feloldatlan asztali szinkronütközés tartozik. Oldd fel az alkalmazásban.'),
  rateLimited: (retryAfterSeconds: number) =>
    new ApiError(429, 'rate_limited', 'Túl sok kérés', 'Túllépted a híváskorlátot. Próbáld újra a Retry-After idő után.', {
      headers: { 'Retry-After': String(retryAfterSeconds) },
    }),
  internal: () => new ApiError(500, 'internal_error', 'Belső hiba', 'Nem várt hiba történt. Hivatkozz a request_id értékre.'),
  unavailable: (retryAfterSeconds = 1) =>
    new ApiError(503, 'service_unavailable', 'Átmeneti hiba', 'A szolgáltatás átmenetileg nem elérhető. Próbáld újra később.', {
      headers: { 'Retry-After': String(retryAfterSeconds) },
    }),
};

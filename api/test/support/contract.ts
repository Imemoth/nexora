// Local checks of the OpenAPI design contract (docs/api/rest-v1). Pure functions over the parsed document, so the checker
// itself can be tested against deliberately broken copies.
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { Ajv2020 } from 'ajv/dist/2020.js';
import addFormats from 'ajv-formats';

export type Json = null | boolean | number | string | Json[] | { [k: string]: Json };
// deliberately loose: this module inspects an untrusted-shape JSON document
// eslint-disable-next-line @typescript-eslint/no-explicit-any
export type Doc = any;

export const CONTRACT_PATH = join(import.meta.dirname, '..', '..', '..', 'docs', 'api', 'rest-v1', 'Nexora-REST-API-v1.openapi.json');

export function loadContract(): Doc {
  return JSON.parse(readFileSync(CONTRACT_PATH, 'utf8'));
}

export const ALL_SCOPES = ['projects:read', 'projects:write', 'projects:delete', 'tasks:read', 'tasks:write', 'tasks:delete'];
const METHODS = ['get', 'head', 'post', 'put', 'patch', 'delete', 'options'];

function* walk(node: Doc, path = ''): Generator<[string, Doc]> {
  yield [path, node];
  if (node && typeof node === 'object') {
    for (const [k, v] of Object.entries(node)) yield* walk(v, `${path}/${k}`);
  }
}

function resolveRef(doc: Doc, ref: string): Doc {
  if (!ref.startsWith('#/')) return undefined;
  let cur = doc;
  for (const seg of ref.slice(2).split('/')) {
    cur = cur?.[seg.replaceAll('~1', '/').replaceAll('~0', '~')];
    if (cur === undefined) return undefined;
  }
  return cur;
}

export function operations(doc: Doc): Array<{ path: string; method: string; op: Doc }> {
  const out = [];
  for (const [path, item] of Object.entries<Doc>(doc.paths ?? {})) {
    for (const method of METHODS) if (item[method]) out.push({ path, method, op: item[method] });
  }
  return out;
}

/** Returns a list of human-readable problems; an empty list means the structural checks passed. */
export function structuralProblems(doc: Doc): string[] {
  const problems: string[] = [];
  if (!/^3\.1\.\d+$/.test(String(doc.openapi))) problems.push(`openapi must be 3.1.x, got ${doc.openapi}`);

  for (const [where, node] of walk(doc)) {
    if (node && typeof node === 'object' && typeof node.$ref === 'string' && resolveRef(doc, node.$ref) === undefined) {
      problems.push(`dangling $ref ${node.$ref} at ${where}`);
    }
  }

  const seen = new Map<string, string>();
  for (const { path, method, op } of operations(doc)) {
    const label = `${method.toUpperCase()} ${path}`;
    if (typeof op.operationId !== 'string' || op.operationId === '') problems.push(`${label}: missing operationId`);
    else if (seen.has(op.operationId)) problems.push(`${label}: duplicate operationId ${op.operationId} (also ${seen.get(op.operationId)})`);
    else seen.set(op.operationId, label);

    const scopes = op['x-nexora-required-scopes'];
    if (!Array.isArray(scopes)) problems.push(`${label}: x-nexora-required-scopes must be an array`);
    else for (const s of scopes) if (!ALL_SCOPES.includes(s)) problems.push(`${label}: unknown scope ${s}`);

    if (method === 'options') {
      if (!Array.isArray(op.security) || op.security.length !== 0) problems.push(`${label}: OPTIONS must declare security: []`);
      if ((scopes ?? []).length !== 0) problems.push(`${label}: OPTIONS must require no scope`);
    }
  }
  return problems;
}

/** Permission-boundary rules from the plan (section 5), checked on the contract: scope per method, write implies read. */
export function permissionProblems(doc: Doc): string[] {
  const problems: string[] = [];
  for (const { path, method, op } of operations(doc)) {
    const label = `${method.toUpperCase()} ${path}`;
    const scopes: string[] = op['x-nexora-required-scopes'] ?? [];
    const resource = path.startsWith('/v1/projects') ? 'projects' : path.startsWith('/v1/tasks') ? 'tasks' : null;
    if (!resource) { problems.push(`${label}: unknown resource`); continue; }
    const read = `${resource}:read`; const write = `${resource}:write`; const del = `${resource}:delete`;
    const want: string[] =
      method === 'get' || method === 'head' ? [read]
      : method === 'post' || method === 'put' || method === 'patch' ? [write, read]
      : method === 'delete' ? [del]
      : [];
    if (JSON.stringify([...scopes].sort()) !== JSON.stringify([...want].sort())) {
      problems.push(`${label}: scopes ${JSON.stringify(scopes)} differ from the plan's ${JSON.stringify(want)}`);
    }
    // every non-OPTIONS operation inherits the global bearer requirement
    if (method !== 'options' && op.security !== undefined && op.security.length === 0) problems.push(`${label}: must not drop authentication`);
  }
  if (JSON.stringify(doc.security) !== JSON.stringify([{ bearerAuth: [] }])) problems.push('global security must be bearerAuth');
  return problems;
}

/** Every read method has a HEAD twin with the same parameters and the same status codes (the plan's HEAD rule). */
export function headParityProblems(doc: Doc): string[] {
  const problems: string[] = [];
  for (const [path, item] of Object.entries<Doc>(doc.paths ?? {})) {
    if (!item.get) continue;
    if (!item.head) { problems.push(`${path}: GET without HEAD`); continue; }
    const params = (o: Doc) => JSON.stringify((o.parameters ?? []).map((p: Doc) => p.$ref ?? `${p.in}:${p.name}`).sort());
    if (params(item.get) !== params(item.head)) problems.push(`${path}: GET and HEAD parameters differ`);
    const codes = (o: Doc) => Object.keys(o.responses).sort().join(',');
    if (codes(item.get) !== codes(item.head)) problems.push(`${path}: GET ${codes(item.get)} vs HEAD ${codes(item.head)}`);
    for (const [code, resp] of Object.entries<Doc>(item.head.responses)) {
      if (resp.$ref ? resp.$ref.includes('/Problem') : resp.content) problems.push(`${path}: HEAD ${code} must not declare a body`);
    }
  }
  return problems;
}

/** Compiles the document's schemas and validates every response/request example against its own schema. */
export function exampleProblems(doc: Doc): string[] {
  const problems: string[] = [];
  const ajv = new Ajv2020({ strict: false, allErrors: true });
  addFormats.default(ajv);
  ajv.addSchema({ $id: 'nexora', components: doc.components }, 'nexora');
  const validatorFor = (schema: Doc) => {
    const copy = JSON.parse(JSON.stringify(schema).replaceAll('#/components/', 'nexora#/components/'));
    return ajv.compile(copy);
  };
  const resolveResp = (r: Doc): Doc => (r.$ref ? resolveRef(doc, r.$ref) : r);
  for (const { path, method, op } of operations(doc)) {
    const label = `${method.toUpperCase()} ${path}`;
    const media = op.requestBody?.content?.['application/json'];
    if (media?.example !== undefined) {
      const v = validatorFor(media.schema);
      if (!v(media.example)) problems.push(`${label}: request example invalid: ${ajv.errorsText(v.errors)}`);
    }
    for (const [code, raw] of Object.entries<Doc>(op.responses ?? {})) {
      const resp = resolveResp(raw);
      const m = resp?.content?.['application/json'] ?? resp?.content?.['application/problem+json'];
      if (m?.example !== undefined) {
        const v = validatorFor(m.schema);
        if (!v(m.example)) problems.push(`${label} ${code}: example invalid: ${ajv.errorsText(v.errors)}`);
      }
    }
  }
  return problems;
}

/** A validator for one component schema, for checking real responses against the contract. */
export function componentValidator(doc: Doc, name: string): (value: unknown) => string | null {
  const ajv = new Ajv2020({ strict: false, allErrors: true });
  addFormats.default(ajv);
  ajv.addSchema({ $id: 'nexora', components: doc.components }, 'nexora');
  const v = ajv.getSchema(`nexora#/components/schemas/${name}`) ?? ajv.compile({ $ref: `nexora#/components/schemas/${name}` });
  return (value) => (v(value) ? null : ajv.errorsText(v.errors));
}

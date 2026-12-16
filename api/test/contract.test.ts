// Local verification of the design contract (docs/api/rest-v1/Nexora-REST-API-v1.openapi.json). No server, no database.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import {
  ALL_SCOPES, componentValidator, exampleProblems, headParityProblems, loadContract, operations, permissionProblems,
  structuralProblems,
} from './support/contract.ts';

const doc = loadContract();
const clone = () => JSON.parse(JSON.stringify(doc));

test('the contract is structurally sound (3.1.x, refs resolve, unique operationIds, scope lists)', () => {
  assert.deepEqual(structuralProblems(doc), []);
});

test('scopes per method follow the plan: read for GET/HEAD, write+read for POST/PUT/PATCH, delete only for DELETE', () => {
  assert.deepEqual(permissionProblems(doc), []);
});

test('every GET has a HEAD twin with the same parameters and status codes and no declared body', () => {
  assert.deepEqual(headParityProblems(doc), []);
});

test('every example in the contract validates against its own schema', () => {
  assert.deepEqual(exampleProblems(doc), []);
});

test('the four paths and their methods match the plan table', () => {
  const have = operations(doc).map((o) => `${o.method.toUpperCase()} ${o.path}`).sort();
  const want = [
    ...['/v1/projects', '/v1/tasks'].flatMap((p) => ['GET', 'HEAD', 'POST', 'OPTIONS'].map((m) => `${m} ${p}`)),
    ...['/v1/projects/{project_id}', '/v1/tasks/{task_id}'].flatMap((p) => ['GET', 'HEAD', 'PUT', 'PATCH', 'DELETE', 'OPTIONS'].map((m) => `${m} ${p}`)),
  ].sort();
  assert.deepEqual(have, want);
});

test('the task list schema never carries notes while the detail schema requires them (plan section 4)', () => {
  const summary = doc.components.schemas.TaskSummary;
  assert.ok(!('notes' in summary.properties));
  assert.ok(doc.components.schemas.Task.required.includes('notes'));
});

test('every non-OPTIONS success response sets Cache-Control: no-store and X-Request-ID', () => {
  for (const { path, method, op } of operations(doc)) {
    if (method === 'options') continue;
    for (const [code, resp] of Object.entries<any>(op.responses)) {
      if (!/^2/.test(code)) continue;
      assert.equal(resp.headers?.['Cache-Control']?.schema?.const, 'no-store', `${method} ${path} ${code}`);
      assert.ok(resp.headers?.['X-Request-ID'], `${method} ${path} ${code}`);
    }
  }
});

test('the contract lists exactly the six plan scopes', () => {
  const used = new Set(operations(doc).flatMap((o) => o.op['x-nexora-required-scopes'] as string[]));
  assert.deepEqual([...used].sort(), [...ALL_SCOPES].sort());
});

test('the schema validators accept the contract example and reject a broken one', () => {
  const page = componentValidator(doc, 'TaskPage');
  const item = doc.paths['/v1/tasks'].get.responses['200'].content['application/json'].example;
  assert.equal(page(item), null);
  assert.notEqual(page({ data: [{ id: 'not-a-uuid' }], next_cursor: null }), null);
  assert.notEqual(page({ data: [], next_cursor: '' }), null, 'empty cursor string is not allowed');
});

// --- the checker must actually catch problems (otherwise a green run proves nothing) -----------------------------------
test('checker catches a dangling $ref', () => {
  const d = clone();
  d.paths['/v1/tasks'].get.responses['400'] = { $ref: '#/components/responses/Nope' };
  assert.ok(structuralProblems(d).some((p) => p.includes('dangling')));
});
test('checker catches a duplicate operationId', () => {
  const d = clone();
  d.paths['/v1/tasks'].head.operationId = d.paths['/v1/tasks'].get.operationId;
  assert.ok(structuralProblems(d).some((p) => p.includes('duplicate operationId')));
});
test('checker catches a wrong scope on a method', () => {
  const d = clone();
  d.paths['/v1/tasks'].get['x-nexora-required-scopes'] = ['tasks:write'];
  assert.ok(permissionProblems(d).some((p) => p.includes('GET /v1/tasks')));
});
test('checker catches an OPTIONS that requires authentication', () => {
  const d = clone();
  delete d.paths['/v1/tasks'].options.security;
  assert.ok(structuralProblems(d).some((p) => p.includes('OPTIONS must declare security')));
});
test('checker catches a HEAD that declares a body and a missing HEAD', () => {
  const d = clone();
  d.paths['/v1/tasks'].head.responses['400'] = { $ref: '#/components/responses/Problem400' };
  assert.ok(headParityProblems(d).some((p) => p.includes('must not declare a body')));
  delete d.paths['/v1/projects'].head;
  assert.ok(headParityProblems(d).some((p) => p.includes('GET without HEAD')));
});
test('checker catches an example that violates its schema', () => {
  const d = clone();
  d.paths['/v1/projects'].get.responses['200'].content['application/json'].example.data[0].version = '0';
  assert.ok(exampleProblems(d).some((p) => p.includes('example invalid')));
});

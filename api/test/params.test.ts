import { test } from 'node:test';
import assert from 'node:assert/strict';
import { ApiError } from '../src/problem.ts';
import { parseId, parseNoQuery, parseProjectListQuery, parseTaskListQuery } from '../src/params.ts';

const sp = (q: string) => new URLSearchParams(q);
const U1 = '8d273b21-cf69-4f3e-b976-e68618c3615c';

function fails(fn: () => unknown, status: number, code: string, field?: string): void {
  try { fn(); } catch (e) {
    assert.ok(e instanceof ApiError, `expected ApiError, got ${String(e)}`);
    assert.equal(e.status, status);
    assert.equal(e.code, code);
    if (field) assert.ok(e.errors?.some((x) => x.field === field), `no error for field ${field}: ${JSON.stringify(e.errors)}`);
    return;
  }
  assert.fail('expected an error');
}

test('project list defaults: limit 25, no cursor, no search', () => {
  assert.deepEqual(parseProjectListQuery(sp('')), { limit: 25, cursor: null, q: null });
});

test('limit accepts 1 and 100 and rejects 0, 101, decimals, signs, text and empty', () => {
  assert.equal(parseProjectListQuery(sp('limit=1')).limit, 1);
  assert.equal(parseProjectListQuery(sp('limit=100')).limit, 100);
  for (const bad of ['0', '101', '2.5', '-1', '+5', 'abc', '', '1e2', '٣']) {
    fails(() => parseProjectListQuery(sp(`limit=${encodeURIComponent(bad)}`)), 422, 'validation_failed', 'limit');
  }
});

test('q is trimmed, must be 1..100 characters after trimming, and is kept verbatim (no wildcard meaning)', () => {
  assert.equal(parseProjectListQuery(sp('q=%20Pr%C3%B3ba%20')).q, 'Próba');
  assert.equal(parseProjectListQuery(sp('q=50%25_off')).q, '50%_off');
  fails(() => parseProjectListQuery(sp('q=')), 422, 'validation_failed', 'q');
  fails(() => parseProjectListQuery(sp('q=%20%20')), 422, 'validation_failed', 'q');
  fails(() => parseProjectListQuery(sp(`q=${'a'.repeat(101)}`)), 422, 'validation_failed', 'q');
  assert.equal(parseProjectListQuery(sp(`q=${'a'.repeat(100)}`)).q?.length, 100);
});

test('unknown and repeated query parameters are rejected instead of silently ignored', () => {
  fails(() => parseProjectListQuery(sp('statuss=done')), 422, 'validation_failed', 'statuss');
  fails(() => parseProjectListQuery(sp('limit=1&limit=2')), 422, 'validation_failed', 'limit');
  fails(() => parseProjectListQuery(sp('project_id=' + U1)), 422, 'validation_failed', 'project_id');
  fails(() => parseNoQuery(sp('x=1')), 400, 'invalid_request'); // the contract documents no 422 for detail endpoints
  parseNoQuery(sp(''));
});

test('task filters: every documented filter is parsed and combined', () => {
  const q = parseTaskListQuery(sp(`project_id=${U1}&parent_id=root&status=open&priority=high&due_from=2027-01-01&due_to=2027-01-31&q=abc&limit=10`));
  assert.deepEqual(q, { limit: 10, cursor: null, q: 'abc', projectId: U1, parentId: 'root', status: 'open', priority: 'high', dueFrom: '2027-01-01', dueTo: '2027-01-31' });
  assert.equal(parseTaskListQuery(sp(`parent_id=${U1}`)).parentId, U1);
});

test('task filter values outside the enums or formats are 422 with the field named', () => {
  fails(() => parseTaskListQuery(sp('status=ready_for_review')), 422, 'validation_failed', 'status');
  fails(() => parseTaskListQuery(sp('priority=urgent')), 422, 'validation_failed', 'priority');
  fails(() => parseTaskListQuery(sp('project_id=nope')), 422, 'validation_failed', 'project_id');
  fails(() => parseTaskListQuery(sp(`project_id=${U1.toUpperCase()}`)), 422, 'validation_failed', 'project_id');
  fails(() => parseTaskListQuery(sp('parent_id=ROOT')), 422, 'validation_failed', 'parent_id');
  fails(() => parseTaskListQuery(sp('due_from=2027-02-30')), 422, 'validation_failed', 'due_from');
  fails(() => parseTaskListQuery(sp('due_to=2027-1-5')), 422, 'validation_failed', 'due_to');
  fails(() => parseTaskListQuery(sp('due_from=2027-01-01T00:00:00Z')), 422, 'validation_failed', 'due_from');
});

test('a reversed due range is 422; equal bounds are fine; leap day is a real date', () => {
  fails(() => parseTaskListQuery(sp('due_from=2027-02-01&due_to=2027-01-31')), 422, 'validation_failed', 'due_to');
  assert.equal(parseTaskListQuery(sp('due_from=2027-02-01&due_to=2027-02-01')).dueFrom, '2027-02-01');
  assert.equal(parseTaskListQuery(sp('due_from=2028-02-29')).dueFrom, '2028-02-29');
  fails(() => parseTaskListQuery(sp('due_from=2027-02-29')), 422, 'validation_failed', 'due_from');
});

test('all invalid fields are reported together', () => {
  try { parseTaskListQuery(sp('status=x&priority=y&limit=0')); assert.fail('no error'); } catch (e) {
    assert.ok(e instanceof ApiError);
    assert.deepEqual(e.errors?.map((x) => x.field).sort(), ['limit', 'priority', 'status']);
  }
});

test('path ids must be canonical lowercase UUIDv4', () => {
  assert.equal(parseId(U1), U1);
  for (const bad of [U1.toUpperCase(), 'nope', U1 + '0', '8d273b21-cf69-1f3e-b976-e68618c3615c', '8d273b21-cf69-4f3e-c976-e68618c3615c', '']) {
    fails(() => parseId(bad), 400, 'invalid_id');
  }
});

// Generates examples/nexora-rest-v1.postman_collection.json (run: node examples/make-postman.mjs). Kept as a script so the
// collection stays diff-able; the JSON is checked in so Postman can import it directly.
import { writeFileSync } from 'node:fs';

const req = (name, method, path, { auth = 'token', headers = [], tests = [], body, pre } = {}) => ({
  name,
  event: [...(pre ? [{ listen: 'prerequest', script: { type: 'text/javascript', exec: pre } }] : []), { listen: 'test', script: { type: 'text/javascript', exec: tests } }],
  request: {
    method,
    header: [...(auth ? [{ key: 'Authorization', value: `Bearer {{${auth}}}` }] : []), ...(body !== undefined ? [{ key: 'Content-Type', value: 'application/json' }] : []), ...headers],
    ...(body !== undefined ? { body: { mode: 'raw', raw: typeof body === 'string' ? body : JSON.stringify(body, null, 2), options: { raw: { language: 'json' } } } } : {}),
    url: { raw: `{{baseUrl}}${path}`, host: ['{{baseUrl}}'], path: path.split('?')[0].split('/').filter(Boolean), query: path.includes('?') ? path.split('?')[1].split('&').map((kv) => { const [key, ...v] = kv.split('='); return { key, value: v.join('=') }; }) : [] },
  },
});
const status = (n) => `pm.test('status ${n}', () => pm.response.to.have.status(${n}));`;
const noStore = `pm.test('Cache-Control: no-store + X-Request-ID', () => { pm.expect(pm.response.headers.get('Cache-Control')).to.eql('no-store'); pm.expect(pm.response.headers.get('X-Request-ID')).to.match(/^[0-9a-f-]{36}$/); });`;
const problem = (code) => `pm.test('problem+json code ${code}', () => { pm.expect(pm.response.headers.get('Content-Type')).to.eql('application/problem+json'); const b = pm.response.json(); pm.expect(b.code).to.eql('${code}'); pm.expect(b.request_id).to.eql(pm.response.headers.get('X-Request-ID')); });`;

const items = [
  { name: 'Projects', item: [
    req('List projects', 'GET', '/v1/projects', { tests: [status(200), noStore, `pm.test('list shape', () => { const b = pm.response.json(); pm.expect(b.data).to.be.an('array'); pm.expect(b).to.have.property('next_cursor'); b.data.forEach(p => pm.expect(Object.keys(p).sort()).to.eql(['created_at','id','name','sort_order','updated_at','version'])); });`] }),
    req('List projects, page of 2 + follow cursor', 'GET', '/v1/projects?limit=2', { tests: [status(200), `pm.test('has next_cursor', () => pm.expect(pm.response.json().next_cursor).to.be.a('string')); pm.collectionVariables.set('cursor', pm.response.json().next_cursor);`] }),
    req('List projects, second page (cursor)', 'GET', '/v1/projects?limit=2&cursor={{cursor}}', { tests: [status(200)] }),
    req('Search projects (case-insensitive, Hungarian)', 'GET', '/v1/projects?q=PR%C3%93BA', { tests: [status(200), `pm.test('found', () => pm.expect(pm.response.json().data.map(p => p.name)).to.include('Próbaprojekt'));`] }),
    req('Project detail (ETag)', 'GET', '/v1/projects/{{projectId}}', { tests: [status(200), `pm.test('strong ETag', () => pm.expect(pm.response.headers.get('ETag')).to.eql('"project-v1-' + pm.response.json().version + '"'));`] }),
    req('HEAD project detail', 'HEAD', '/v1/projects/{{projectId}}', { tests: [status(200), `pm.test('no body', () => pm.expect(pm.response.text()).to.eql(''));`, `pm.test('ETag present', () => pm.expect(pm.response.headers.get('ETag')).to.match(/^"project-v1-[1-9][0-9]*"$/));`] }),
  ] },
  { name: 'Tasks', item: [
    req('List tasks (summary, no notes)', 'GET', '/v1/tasks?limit=5', { tests: [status(200), `pm.test('no notes in list', () => pm.response.json().data.forEach(t => pm.expect(t).to.not.have.property('notes')));`] }),
    req('Filter: status=done', 'GET', '/v1/tasks?status=done', { tests: [status(200), `pm.test('all done', () => pm.response.json().data.forEach(t => pm.expect(t.status).to.eql('done')));`] }),
    req('Filter: due range', 'GET', '/v1/tasks?due_from=2027-01-15&due_to=2027-01-19', { tests: [status(200), `pm.test('only inside range', () => pm.response.json().data.forEach(t => pm.expect(t.due_date >= '2027-01-15' && t.due_date <= '2027-01-19').to.be.true));`] }),
    req('Filter: parent_id=root in a project', 'GET', '/v1/tasks?project_id={{projectId}}&parent_id=root', { tests: [status(200), `pm.test('top level only', () => pm.response.json().data.forEach(t => pm.expect(t.parent_id).to.eql(null)));`] }),
    req('Task detail (notes + ETag)', 'GET', '/v1/tasks/{{taskId}}', { tests: [status(200), `pm.test('notes + ETag', () => { const b = pm.response.json(); pm.expect(b.notes).to.be.a('string'); pm.expect(pm.response.headers.get('ETag')).to.eql('"task-v1-' + b.version + '"'); });`] }),
    req('HEAD task detail', 'HEAD', '/v1/tasks/{{taskId}}', { tests: [status(200), `pm.test('no body', () => pm.expect(pm.response.text()).to.eql(''));`] }),
  ] },
  { name: 'Permission boundary', item: [
    req('No token -> 401', 'GET', '/v1/tasks', { auth: null, tests: [status(401), problem('authentication_required'), `pm.test('Bearer challenge', () => pm.expect(pm.response.headers.get('WWW-Authenticate')).to.include('Bearer'));`] }),
    req('Garbage token -> 401', 'GET', '/v1/tasks', { auth: 'badToken', tests: [status(401), problem('invalid_token')] }),
    req('tasks:read token on projects -> 403', 'GET', '/v1/projects', { auth: 'tokenTasksOnly', tests: [status(403), problem('insufficient_scope')] }),
    req('tasks:read token on tasks -> 200', 'GET', '/v1/tasks', { auth: 'tokenTasksOnly', tests: [status(200)] }),
    req('Other account sees only its own tasks', 'GET', '/v1/tasks', { auth: 'tokenOther', tests: [status(200), `pm.test("none of account A's task ids", () => pm.expect(pm.response.text()).to.not.include(pm.variables.get('taskId')));`] }),
    req("Other account: A's task -> 404", 'GET', '/v1/tasks/{{taskId}}', { auth: 'tokenOther', tests: [status(404), problem('not_found')] }),
    req('Allow-listed token: other project -> 404', 'GET', '/v1/projects/{{otherProjectId}}', { auth: 'tokenAllowlist', tests: [status(404)] }),
  ] },
  { name: 'Errors, OPTIONS, methods', item: [
    req('Bad filter -> 422', 'GET', '/v1/tasks?status=bogus', { tests: [status(422), problem('validation_failed')] }),
    req('Bad cursor -> 400', 'GET', '/v1/tasks?cursor=garbage', { tests: [status(400), problem('invalid_cursor')] }),
    req('Malformed id -> 400', 'GET', '/v1/tasks/not-a-uuid', { tests: [status(400), problem('invalid_id')] }),
    req('OPTIONS (no auth)', 'OPTIONS', '/v1/tasks', { auth: null, tests: [status(204), `pm.test('Allow', () => pm.expect(pm.response.headers.get('Allow')).to.eql('GET, HEAD, POST, OPTIONS'));`] }),
    req('OPTIONS on a detail route (no auth)', 'OPTIONS', '/v1/tasks/{{taskId}}', { auth: null, tests: [status(204), `pm.test('Allow', () => pm.expect(pm.response.headers.get('Allow')).to.eql('GET, HEAD, PUT, PATCH, DELETE, OPTIONS'));`] }),
    req('OPTIONS preflight, approved origin', 'OPTIONS', '/v1/tasks', { auth: null, headers: [{ key: 'Origin', value: '{{origin}}' }, { key: 'Access-Control-Request-Method', value: 'GET' }], tests: [status(204), `pm.test('exact origin, never *', () => pm.expect(pm.response.headers.get('Access-Control-Allow-Origin')).to.eql(pm.variables.get('origin')));`] }),
    req('OPTIONS preflight, foreign origin -> 403', 'OPTIONS', '/v1/tasks', { auth: null, headers: [{ key: 'Origin', value: 'http://evil.example' }], tests: [status(403)] }),
    req('PATCH on a collection -> 405 with that route\'s Allow', 'PATCH', '/v1/tasks', { tests: [status(405), `pm.test('Allow', () => pm.expect(pm.response.headers.get('Allow')).to.eql('GET, HEAD, POST, OPTIONS'));`] }),
  ] },
  { name: 'Writes (run this folder top to bottom; it creates and deletes its own synthetic data)', item: [
    req('POST project without Idempotency-Key -> 400', 'POST', '/v1/projects', { auth: 'tokenRw', body: { name: 'Postman projekt' }, tests: [status(400), problem('invalid_idempotency_key')] }),
    req('POST project -> 201 (Location, ETag)', 'POST', '/v1/projects', { auth: 'tokenRw', body: { name: 'Postman projekt' }, headers: [{ key: 'Idempotency-Key', value: '{{idemProject}}' }],
      pre: [`pm.collectionVariables.set('idemProject', pm.variables.replaceIn('{{$guid}}'));`],
      tests: [status(201), `const b = pm.response.json(); pm.collectionVariables.set('newProjectId', b.id);`, `pm.test('Location + ETag', () => { pm.expect(pm.response.headers.get('Location')).to.eql('/v1/projects/' + pm.response.json().id); pm.expect(pm.response.headers.get('ETag')).to.eql('"project-v1-1"'); });`] }),
    req('POST project again with the same key -> replay', 'POST', '/v1/projects', { auth: 'tokenRw', body: { name: 'Postman projekt' }, headers: [{ key: 'Idempotency-Key', value: '{{idemProject}}' }],
      tests: [status(201), `pm.test('replayed, same id', () => { pm.expect(pm.response.headers.get('Idempotency-Replayed')).to.eql('true'); pm.expect(pm.response.json().id).to.eql(pm.collectionVariables.get('newProjectId')); });`] }),
    req('POST project, same key, other body -> 409', 'POST', '/v1/projects', { auth: 'tokenRw', body: { name: 'Mas nev' }, headers: [{ key: 'Idempotency-Key', value: '{{idemProject}}' }], tests: [status(409), problem('idempotency_conflict')] }),
    req('POST task -> 201', 'POST', '/v1/tasks', { auth: 'tokenRw', body: '{\n  "project_id": "{{newProjectId}}",\n  "title": "Postman feladat",\n  "due_date": "2027-09-01",\n  "due_time": "09:30"\n}', headers: [{ key: 'Idempotency-Key', value: '{{idemTask}}' }],
      pre: [`pm.collectionVariables.set('idemTask', pm.variables.replaceIn('{{$guid}}'));`],
      tests: [status(201), `pm.collectionVariables.set('newTaskId', pm.response.json().id);`, `pm.test('defaults', () => { const b = pm.response.json(); pm.expect(b.status).to.eql('open'); pm.expect(b.priority).to.eql('none'); pm.expect(b.completed_at).to.eql(null); });`] }),
    req('POST task with an unknown field -> 422', 'POST', '/v1/tasks', { auth: 'tokenRw', body: '{ "project_id": "{{newProjectId}}", "title": "x", "bogus": 1 }', headers: [{ key: 'Idempotency-Key', value: '{{$guid}}' }], tests: [status(422), problem('validation_failed'), `pm.test('field error', () => pm.expect(pm.response.json().errors[0].code).to.eql('unknown_field'));`] }),
    req('PATCH task without If-Match -> 428', 'PATCH', '/v1/tasks/{{newTaskId}}', { auth: 'tokenRw', body: { status: 'done' }, tests: [status(428), problem('precondition_required')] }),
    req('PATCH task with a stale tag -> 412', 'PATCH', '/v1/tasks/{{newTaskId}}', { auth: 'tokenRw', body: { status: 'done' }, headers: [{ key: 'If-Match', value: '"task-v1-99"' }], tests: [status(412), problem('stale_version')] }),
    req('PATCH task -> done (200, ETag v2)', 'PATCH', '/v1/tasks/{{newTaskId}}', { auth: 'tokenRw', body: { status: 'done' }, headers: [{ key: 'If-Match', value: '"task-v1-1"' }],
      tests: [status(200), `pm.test('completed_at set, ETag v2', () => { pm.expect(pm.response.json().completed_at).to.be.a('string'); pm.expect(pm.response.headers.get('ETag')).to.eql('"task-v1-2"'); });`] }),
    req('PUT task (replace everything) -> 200, no ETag header', 'PUT', '/v1/tasks/{{newTaskId}}', { auth: 'tokenRw', body: { parent_id: null, title: 'Postman csere', notes: '', status: 'open', priority: 'low', due_date: null, due_time: null, sort_order: 3 }, headers: [{ key: 'If-Match', value: '"task-v1-2"' }],
      tests: [status(200), `pm.test('replaced, completed_at cleared, no ETag', () => { const b = pm.response.json(); pm.expect(b.title).to.eql('Postman csere'); pm.expect(b.completed_at).to.eql(null); pm.expect(pm.response.headers.has('ETag')).to.eql(false); });`] }),
    req('DELETE project that still has a task -> 409', 'DELETE', '/v1/projects/{{newProjectId}}', { auth: 'tokenAll', headers: [{ key: 'If-Match', value: '"project-v1-1"' }], tests: [status(409), problem('resource_not_empty')] }),
    req('DELETE task with a read+write token -> 403', 'DELETE', '/v1/tasks/{{newTaskId}}', { auth: 'tokenRw', headers: [{ key: 'If-Match', value: '"task-v1-3"' }], tests: [status(403), problem('insufficient_scope')] }),
    req('DELETE task -> 204', 'DELETE', '/v1/tasks/{{newTaskId}}', { auth: 'tokenAll', headers: [{ key: 'If-Match', value: '"task-v1-3"' }], tests: [status(204), `pm.test('no body', () => pm.expect(pm.response.text()).to.eql(''));`] }),
    req('GET the deleted task -> 404', 'GET', '/v1/tasks/{{newTaskId}}', { auth: 'tokenAll', tests: [status(404), problem('not_found')] }),
    req('DELETE project -> 204', 'DELETE', '/v1/projects/{{newProjectId}}', { auth: 'tokenAll', headers: [{ key: 'If-Match', value: '"project-v1-1"' }], tests: [status(204)] }),
  ] },
];

const collection = {
  info: { name: 'Nexora REST API v1 (read and write)', schema: 'https://schema.getpostman.com/json/collection/v2.1.0/collection.json', description: 'GET / HEAD / OPTIONS / POST / PUT / PATCH / DELETE on projects and tasks. Set the variables below (synthetic local tokens only; never a real token in a shared collection).' },
  variable: ['baseUrl', 'token', 'tokenTasksOnly', 'tokenOther', 'tokenAllowlist', 'tokenRw', 'tokenAll', 'badToken', 'projectId', 'otherProjectId', 'taskId', 'origin', 'cursor', 'idemProject', 'idemTask', 'newProjectId', 'newTaskId'].map((key) => ({ key, value: key === 'badToken' ? 'nxr_not-a-real-token' : '' })),
  item: items,
};
writeFileSync(new URL('./nexora-rest-v1.postman_collection.json', import.meta.url), JSON.stringify(collection, null, 2));

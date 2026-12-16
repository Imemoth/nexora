// Browser walk-through with two separate test accounts (two isolated browser contexts):
// grant -> assignment -> status change (incl. a lost answer) -> revocation, keyboard only where it matters.
// Needs a running dev gateway with ORG_DEV_FAULTS=1 and a freshly seeded stack (scripts/seed.mjs). LOCAL/CI ONLY.
//   ORG_BASE_URL=http://127.0.0.1:5180 ORG_DB_URL=<local db> [ORG_SHOTS=dir] node --test e2e/
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';
import pg from 'pg';

const require = createRequire(import.meta.url);
let chromium;
try { ({ chromium } = require('playwright')); } catch { ({ chromium } = require(path.join(process.env.NODE_PATH ?? '', 'playwright'))); }

const base = process.env.ORG_BASE_URL ?? 'http://127.0.0.1:5180';
const DB = process.env.ORG_DB_URL ?? 'postgresql://postgres:postgres@127.0.0.1:54322/postgres';
const shots = process.env.ORG_SHOTS;
if (!/(127\.0\.0\.1|localhost)/.test(base)) throw new Error('local only');
const acc = fs.readFileSync(path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..', '.local', 'test-accounts.txt'), 'utf8');
const cred = (role) => { const m = acc.match(new RegExp(`^${role}: (\\S+)\\s+(\\S+)`, 'm')); return { email: m[1], password: m[2] }; };
const ADMIN = cred('admin'); const EVA = cred('member');
const TASK_Q = "select * from nexora_org.tasks where title = 'Ajánlatkérés: irodaszer' and assignee_id = (select id from auth.users where email = $1)";
const WRITE = /\/rpc\/nexora_org_(task_create|task_update|task_assign|admin_grant|admin_revoke)$/;

let browser, admin, eva, db; let shot = 0;
async function snap(page, name) { if (shots) { fs.mkdirSync(shots, { recursive: true }); await page.screenshot({ path: path.join(shots, `${String(++shot).padStart(2, '0')}-${name}.png`) }); } }
async function open(who) {
  const context = await browser.newContext({ viewport: { width: 1100, height: 760 }, deviceScaleFactor: 2 });
  const page = await context.newPage();
  page.writes = [];
  page.on('request', (r) => { if (r.method() === 'POST' && WRITE.test(r.url())) page.writes.push(r.url().split('nexora_org_')[1]); });
  await page.addInitScript(() => {
    window.__ann = [];
    document.addEventListener('DOMContentLoaded', () => {
      const live = document.getElementById('live');
      new MutationObserver(() => { const t = live.textContent.trim(); if (t) window.__ann.push(t); }).observe(live, { childList: true, characterData: true, subtree: true });
    });
  });
  await page.goto(base);
  await page.getByLabel('E-mail').fill(who.email);
  await page.getByLabel('Jelszó').fill(who.password);
  await page.keyboard.press('Enter');
  await page.getByRole('heading', { name: 'Nekem kiosztva' }).waitFor();
  return page;
}
const announced = (page) => page.evaluate(() => window.__ann);
async function waitAnn(page, needle) {
  for (let i = 0; i < 80; i++) { if ((await announced(page)).some((t) => t.includes(needle))) return; await page.waitForTimeout(100); }
  assert.fail(`not announced: ${needle}\n${(await announced(page)).join('\n')}`);
}
const focused = (page) => page.evaluate(() => { const e = document.activeElement; return `${e.tagName.toLowerCase()}:${e.getAttribute('aria-label') ?? e.textContent.trim()}`; });
async function tabUntil(page, re, max = 40) {
  for (let i = 0; i < max; i++) { await page.keyboard.press('Tab'); if (re.test(await focused(page))) return i + 1; }
  assert.fail(`Tab never reached ${re}`);
}

before(async () => {
  browser = await chromium.launch();
  db = new pg.Client({ connectionString: DB }); await db.connect();
  admin = await open(ADMIN);
});
after(async () => { await browser?.close(); await db?.end(); });

test('0. admin: unchanged value - Mentés sends nothing', async () => {
  await admin.getByRole('link', { name: 'Projektjogok' }).click();
  await admin.getByRole('heading', { name: /Projektjogok/ }).waitFor();
  await admin.getByRole('button', { name: /^Mentés: admin\.teszt/ }).click();    // unchanged value: nothing is sent
  assert.deepEqual(admin.writes, []);
  await waitAnn(admin, 'Nincs mentendő változás');
});

test('1. admin: arrow keys in the role select send nothing; Esc drops the change; Mentés grants', async () => {
  const sel = admin.getByRole('combobox', { name: /^Jog: admin\.teszt/ });
  await sel.focus();
  for (const k of ['ArrowUp', 'ArrowDown', 'ArrowUp']) await admin.keyboard.press(k);
  await admin.waitForTimeout(400);
  assert.deepEqual(admin.writes, [], 'intermediate values must not send a request');
  await admin.keyboard.press('Escape');
  await waitAnn(admin, 'Módosítás elvetve');
  assert.equal(await sel.inputValue(), 'editor');
  // grant Éva Szerkesztő through the add form, keyboard only
  await admin.getByLabel('Tag', { exact: true }).focus();
  await admin.getByLabel('Tag', { exact: true }).selectOption({ label: EVA.email });
  await admin.keyboard.press('Tab');
  await admin.getByLabel('Jog', { exact: true }).selectOption('editor');
  await admin.keyboard.press('Tab'); await admin.keyboard.press('Enter');
  await waitAnn(admin, `Mentve: ${EVA.email} – Szerkesztő jogot kapott`);
  await snap(admin, 'admin-jogadas');
  assert.deepEqual(admin.writes.splice(0), ['admin_grant']);
});

test('2. admin: assigns a task to Éva with an explicit Mentés', async () => {
  await admin.getByRole('link', { name: 'Projekt feladatai' }).click();
  await admin.getByRole('heading', { name: 'Projekt feladatai' }).waitFor();
  const sel = admin.getByRole('combobox', { name: 'Felelős: Ajánlatkérés: irodaszer' });
  await sel.selectOption({ label: EVA.email });
  assert.deepEqual(admin.writes, []);
  await admin.getByRole('button', { name: 'Mentés: Ajánlatkérés: irodaszer' }).click();
  await waitAnn(admin, `Mentve: Ajánlatkérés: irodaszer – felelős: ${EVA.email}`);
  await snap(admin, 'admin-kiosztas');
  assert.deepEqual(admin.writes.splice(0), ['task_assign']);
});

test('3. Éva (second account): sees the task, keyboard status change, nothing sent until Mentés', async (t) => {
  eva = await open(EVA);
  await eva.getByRole('rowheader', { name: 'Ajánlatkérés: irodaszer' }).waitFor();
  await snap(eva, 'eva-nekem-kiosztva');
  const tabs = await tabUntil(eva, /^select:Állapot: Ajánlatkérés/);
  for (let i = 0; i < 3; i++) await eva.keyboard.press('ArrowDown');
  await eva.waitForTimeout(400);
  assert.deepEqual(eva.writes, [], 'arrow keys alone send nothing');
  await eva.keyboard.press('Tab');
  assert.match(await focused(eva), /Mentés: Ajánlatkérés/);
  await eva.keyboard.press('Enter');
  await waitAnn(eva, 'Mentve: Ajánlatkérés: irodaszer – Kész');
  assert.match(await focused(eva), /Mentés: Ajánlatkérés/, 'focus stays on the button');
  assert.deepEqual(eva.writes.splice(0), ['task_update']);
  await snap(eva, 'eva-statusz-mentve');
  t.diagnostic(`keys: ${tabs} Tab + 3 arrows + Tab + Enter`);
});

test('4. Éva: lost answer -> "nem tudjuk", retried with the same id, executed once', async () => {
  const before = (await db.query(TASK_Q.replace('*', 'version'), [EVA.email])).rows[0].version;
  assert.equal((await fetch(`${base}/__dev/drop-next-write`, { method: 'POST' })).status, 204, 'gateway needs ORG_DEV_FAULTS=1');
  await eva.getByRole('combobox', { name: 'Állapot: Ajánlatkérés: irodaszer' }).selectOption('review');
  await eva.getByRole('button', { name: 'Mentés: Ajánlatkérés: irodaszer' }).click();
  await waitAnn(eva, 'Nem tudjuk, mentődött-e: Ajánlatkérés: irodaszer');
  await waitAnn(eva, 'Mentve: Ajánlatkérés: irodaszer – Ellenőrzés');
  const after = (await db.query(TASK_Q.replace('*', 'version'), [EVA.email])).rows[0].version;
  assert.equal(Number(after), Number(before) + 1, 'executed exactly once');
  const sent = eva.writes.splice(0);
  assert.equal(sent.length, 2); // the original and the retry with the same request id
  const anns = await announced(eva);
  const i = anns.findIndex((t) => t.startsWith('Nem tudjuk')); const j = anns.findIndex((t) => t.startsWith('Mentve: Ajánlatkérés: irodaszer – Ellenőrzés'));
  assert.ok(i >= 0 && j > i, 'unknown first, then the outcome; never reported as failure');
});

test('5. admin: revoke dialog - cancel returns focus to the trigger; confirm revokes', async () => {
  await admin.getByRole('link', { name: 'Projektjogok' }).click();
  await admin.getByRole('heading', { name: /Projektjogok/ }).waitFor();
  const trigger = admin.getByRole('button', { name: `Visszavonás: ${EVA.email}` });
  await trigger.focus(); await admin.keyboard.press('Enter');
  const dlg = admin.getByRole('dialog', { name: 'Jog visszavonása' });
  await dlg.waitFor();
  assert.match(await dlg.textContent(), /nyitott kiosztása: az megmarad, de hozzáférés nélkül jelölve/);
  assert.equal(await focused(admin), 'button:Mégse');
  await snap(admin, 'admin-visszavonas-parbeszed');
  await admin.keyboard.press('Escape');
  await waitAnn(admin, 'Visszavonás megszakítva');
  assert.equal(await focused(admin), `button:Visszavonás: ${EVA.email}`);
  assert.deepEqual(admin.writes, []);
  await admin.keyboard.press('Enter'); await dlg.waitFor();
  await admin.keyboard.press('Tab'); assert.equal(await focused(admin), 'button:Visszavonás');
  await admin.keyboard.press('Enter');
  await waitAnn(admin, `Mentve: ${EVA.email} jogát visszavontuk`);
  assert.match(await focused(admin), /^button:Visszavonás: admin\.teszt|^h1:/);
  assert.deepEqual(admin.writes.splice(0), ['admin_revoke']);
  await snap(admin, 'admin-visszavonva');
});

test('6. Éva: open view keeps rows until the next check; the check empties it; a write is refused', async () => {
  assert.equal(await eva.getByRole('rowheader', { name: 'Ajánlatkérés: irodaszer' }).count(), 1, 'still shown before any check');
  // a write from the stale view is refused by the server and empties the view
  await eva.getByRole('combobox', { name: 'Állapot: Ajánlatkérés: irodaszer' }).selectOption('done');
  await eva.getByRole('button', { name: 'Mentés: Ajánlatkérés: irodaszer' }).click();
  await waitAnn(eva, 'Ehhez a projekthez már nincs hozzáférésed');
  assert.equal(await eva.getByRole('rowheader', { name: 'Ajánlatkérés: irodaszer' }).count(), 0);
  const st = (await db.query(TASK_Q.replace('*', 'status'), [EVA.email])).rows[0].status;
  assert.equal(st, 'review', 'nothing written after revocation');
  await snap(eva, 'eva-hozzaferes-elveszett');
  // the admin's task view shows the kept assignment, flagged
  await admin.getByRole('link', { name: 'Projekt feladatai' }).click();
  await admin.locator('.flag', { hasText: 'hozzáférés nélkül' }).first().waitFor();
  await snap(admin, 'admin-kiosztas-hozzaferes-nelkul');
});

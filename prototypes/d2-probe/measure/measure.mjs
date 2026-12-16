// D2 probe measurements (Playwright + Chromium). Usage: node measure.mjs <ts-dist-dir> <flutter-build-web-dir> <out.json>
// The accessibility data comes from Chromium's own accessibility tree (CDP Accessibility.getFullAXTree): the tree that
// Windows screen readers (NVDA, JAWS, Narrator) read through UIA/IA2. It is a proxy for a screen reader, not NVDA speech.
import { createRequire } from 'node:module';
const { chromium } = createRequire(import.meta.url)('playwright');
import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import zlib from 'node:zlib';

const [APP, DIR, OUT] = process.argv.slice(2);   // APP: typescript | flutter_web
const TYPES = { '.html': 'text/html', '.js': 'text/javascript', '.mjs': 'text/javascript', '.css': 'text/css', '.json': 'application/json',
  '.wasm': 'application/wasm', '.png': 'image/png', '.otf': 'font/otf', '.ttf': 'font/ttf', '.bin': 'application/octet-stream' };

// static server with gzip (what any real host does)
function serve(dir) {
  const srv = http.createServer((req, res) => {
    let p = decodeURIComponent(new URL(req.url, 'http://x').pathname);
    if (p.endsWith('/')) p += 'index.html';
    const f = path.join(dir, p);
    if (!f.startsWith(dir) || !fs.existsSync(f)) { res.writeHead(404); res.end(); return; }
    let body = fs.readFileSync(f);
    const headers = { 'content-type': TYPES[path.extname(f)] ?? 'application/octet-stream', 'cache-control': 'no-store' };
    if (/gzip/.test(req.headers['accept-encoding'] ?? '')) { body = zlib.gzipSync(body, { level: 9 }); headers['content-encoding'] = 'gzip'; }
    res.writeHead(200, headers); res.end(body);
  });
  return new Promise((r) => srv.listen(0, '127.0.0.1', () => r({ srv, url: `http://127.0.0.1:${srv.address().port}/` })));
}

const LIVE_HOOK = () => {
  window.__ann = [];
  const seen = new WeakMap();
  const scan = () => {
    for (const el of document.querySelectorAll('[aria-live]')) {
      const t = (el.textContent ?? '').trim();
      if (t && seen.get(el) !== t) { seen.set(el, t); window.__ann.push({ t: Math.round(performance.now()), text: t }); }
    }
  };
  new MutationObserver(scan).observe(document, { subtree: true, childList: true, characterData: true, attributes: true });
};

async function axNodes(page) {
  const cdp = await page.context().newCDPSession(page);
  const { nodes } = await cdp.send('Accessibility.getFullAXTree');
  await cdp.detach();
  return nodes.filter((n) => !n.ignored).map((n) => ({
    role: n.role?.value, name: n.name?.value ?? '', value: n.value?.value,
    focused: n.properties?.some((p) => p.name === 'focused' && p.value.value) ?? false,
    focusable: n.properties?.some((p) => p.name === 'focusable' && p.value.value) ?? false,
    expanded: n.properties?.find((p) => p.name === 'expanded')?.value.value,
  }));
}
const focusedNode = async (page) => (await axNodes(page)).filter((n) => n.focused).pop() ?? null;
const desc = (n) => n ? `${n.role}: ${n.name}${n.value !== undefined && n.value !== '' ? ` = ${n.value}` : ''}` : '(semmi)';
async function waitAx(page, pred, ms = 8000) {
  const end = Date.now() + ms;
  while (Date.now() < end) { const nodes = await axNodes(page); if (nodes.some(pred)) return true; await page.waitForTimeout(100); }
  return false;
}
async function announcements(page) { return page.evaluate(() => window.__ann.map((a) => a.text)); }
async function waitAnn(page, needle, ms = 8000) {
  const end = Date.now() + ms;
  while (Date.now() < end) { if ((await announcements(page)).some((t) => t.includes(needle))) return true; await page.waitForTimeout(100); }
  return false;
}

async function open(browser, url, { throttle = false } = {}) {
  const context = await browser.newContext({ viewport: { width: 1280, height: 900 }, deviceScaleFactor: 1 });
  const page = await context.newPage();
  await page.addInitScript(LIVE_HOOK);
  const cdp = await context.newCDPSession(page);
  await cdp.send('Network.enable');
  await cdp.send('Network.setCacheDisabled', { cacheDisabled: true });
  if (throttle) {
    await cdp.send('Network.emulateNetworkConditions', { offline: false, latency: 150, downloadThroughput: 1.6e6 / 8, uploadThroughput: 0.75e6 / 8 });
    await cdp.send('Emulation.setCPUThrottlingRate', { rate: 4 });
  }
  let bytes = 0, requests = 0; const hosts = {};
  cdp.on('Network.loadingFinished', (e) => { bytes += e.encodedDataLength; requests++; });
  cdp.on('Network.requestWillBeSent', (e) => { const h = new URL(e.request.url).host; hosts[h] = (hosts[h] ?? 0) + 1; });
  const t0 = Date.now();
  await page.goto(url);
  await page.getByRole('heading', { name: 'Nekem kiosztva' }).waitFor({ timeout: 120000 });
  const tHeading = Date.now() - t0;
  await waitAx(page, (n) => /Szállítói/.test(n.name), 120000);   // the 2nd row, whatever role it is exposed with
  const tRows = Date.now() - t0;
  await page.waitForTimeout(1500);
  return { context, page, cdp, load: { ms_heading_in_ax: tHeading, ms_rows_ready: tRows, bytes, requests, hosts } };
}

// Tab from the document start; record what the accessibility tree reports as focused.
async function tabSequence(page, max = 30) {
  await page.mouse.click(5, 895);
  const seq = [];
  for (let i = 0; i < max; i++) { await page.keyboard.press('Tab'); seq.push(desc(await focusedNode(page))); }
  return seq;
}
async function tabTo(page, re, max = 40) {
  await page.mouse.click(5, 895);
  for (let i = 1; i <= max; i++) {
    await page.keyboard.press('Tab');
    const n = await focusedNode(page);
    if (n && re.test(n.name)) return { tabs: i, node: desc(n) };
  }
  return { tabs: null };
}

// try the keyboard strategies a user would try on a select-like control; report the first that works
const STRATEGIES = [
  { name: 'ArrowDown xN (érték azonnal vált)', keys: (n) => Array(n).fill('ArrowDown') },
  { name: 'Enter, ArrowDown xN, Enter', keys: (n) => ['Enter', ...Array(n).fill('ArrowDown'), 'Enter'] },
  { name: 'Space, ArrowDown xN, Enter', keys: (n) => ['Space', ...Array(n).fill('ArrowDown'), 'Enter'] },
  { name: 'Alt+ArrowDown, ArrowDown xN, Enter', keys: (n) => ['Alt+ArrowDown', ...Array(n).fill('ArrowDown'), 'Enter'] },
];
async function selectByKeyboard(browser, url, target, steps, expectAnn, before) {
  const tried = [];
  for (const s of STRATEGIES) {
    const { context, page } = await open(browser, url);
    if (before) await before(page);
    const nav = await tabTo(page, target);
    if (!nav.tabs) { tried.push({ strategy: s.name, reached: false }); await context.close(); continue; }
    const keys = s.keys(steps);
    for (const k of keys) { await page.keyboard.press(k); await page.waitForTimeout(150); }
    const ok = await waitAnn(page, expectAnn, 4000);
    const anns = await announcements(page);
    const saves = anns.filter((a) => a.startsWith('Mentve')).length;
    const r = { strategy: s.name, reached: true, tabs: nav.tabs, focused: nav.node, keys_after_focus: keys.length, total_keys: nav.tabs + keys.length, success: ok, saves_triggered: saves, announcements: anns };
    tried.push(r); await context.close();
    if (ok) return { result: r, tried };
  }
  return { result: null, tried };
}

async function roleSummary(page) {
  const nodes = await axNodes(page);
  const count = {};
  for (const n of nodes) count[n.role] = (count[n.role] ?? 0) + 1;
  const interactive = new Set(['button', 'combobox', 'link', 'menuitem', 'textbox', 'checkbox', 'radio', 'tab', 'option', 'listbox', 'PopUpButton']);
  return {
    roles: count,
    unnamed_interactive: nodes.filter((n) => interactive.has(n.role) && !n.name.trim()).map(desc),
    comboboxes: nodes.filter((n) => n.role === 'combobox' || n.role === 'PopUpButton').map(desc),
    headings: nodes.filter((n) => n.role === 'heading').map(desc),
    has_table: ['table', 'grid'].some((r) => count[r]), has_columnheader: !!count.columnheader, has_rowheader: !!count.rowheader,
  };
}

async function measureApp(browser, name, url) {
  const res = { name, url };
  const log = (m) => console.error(`[${name}] ${m}`);
  // 1. load (5 cold runs each)
  for (const throttle of [false, true]) {
    const runs = [];
    for (let i = 0; i < 5; i++) { const o = await open(browser, url, { throttle }); runs.push(o.load); await o.context.close(); }
    const med = (k) => runs.map((r) => r[k]).sort((a, b) => a - b)[2];
    res[throttle ? 'load_throttled' : 'load'] = { median_ms_heading_in_ax: med('ms_heading_in_ax'), median_ms_rows_ready: med('ms_rows_ready'),
      bytes: runs[0].bytes, requests: runs[0].requests, hosts: runs[0].hosts, runs };
  }
  log('load done');
  // 2. tab sequence + accessibility tree, view 1 and view 2
  {
    const { context, page } = await open(browser, url);
    res.view1_ax = await roleSummary(page);
    res.view1_tab_sequence = await tabSequence(page, 16);
    await page.getByRole('button', { name: 'Projektjogok' }).or(page.getByRole('link', { name: 'Projektjogok' })).first().click();
    await page.getByRole('heading', { name: /Projektjogok/ }).waitFor();
    await page.waitForTimeout(800);
    res.view2_ax = await roleSummary(page);
    res.view2_tab_sequence = await tabSequence(page, 16);
    await context.close();
  }
  log('ax done');
  // 3. K1: 2nd task -> Kész by keyboard only
  res.K1 = await selectByKeyboard(browser, url, /Szállítói/, 3, 'Mentve: Szállítói szerződés átnézése – Kész');
  // K2: Dani -> Szerkesztő (view 2)
  const toRights = async (page) => {
    await page.getByRole('button', { name: 'Projektjogok' }).or(page.getByRole('link', { name: 'Projektjogok' })).first().click();
    await page.getByRole('heading', { name: /Projektjogok/ }).waitFor(); await page.waitForTimeout(800);
  };
  res.K2 = await selectByKeyboard(browser, url, /Jog: Dani|Dani/, 1, 'Mentve: Dani – Szerkesztő', toRights);
  log('K1/K2 done');
  // K3/K4: revoke Anna through the dialog, keyboard only; Escape case
  for (const [key, confirm] of [['K3', true], ['K4', false]]) {
    const { context, page } = await open(browser, url);
    await toRights(page);
    const nav = await tabTo(page, /Visszavonás: Anna/);
    const r = { tabs_to_trigger: nav.tabs };
    await page.keyboard.press('Enter'); await page.waitForTimeout(800);
    const nodes = await axNodes(page);
    r.dialog = nodes.filter((n) => /dialog/i.test(n.role)).map(desc);
    r.dialog_text_in_ax = nodes.some((n) => /kiosztásai megmaradnak/.test(n.name));
    r.focus_in_dialog = desc(await focusedNode(page));
    if (confirm) {
      let keys = 0;
      for (let i = 0; i < 4; i++) { const f = await focusedNode(page); if (f && f.name === 'Visszavonás') break; await page.keyboard.press('Tab'); keys++; await page.waitForTimeout(100); }
      await page.keyboard.press('Enter'); keys++;
      r.keys_inside_dialog = keys;
      r.success = await waitAnn(page, 'Mentve: Anna jogát visszavontuk');
      await page.waitForTimeout(500);
      r.focus_after = desc(await focusedNode(page));
    } else {
      await page.keyboard.press('Escape'); await page.waitForTimeout(600);
      r.focus_after_escape = desc(await focusedNode(page));
      r.focus_returned_to_trigger = /Visszavonás: Anna/.test(r.focus_after_escape);
    }
    res[key] = r; await context.close();
  }
  log('K3/K4 done');
  // 4. save-state announcements: conflict, unknown -> retry, revoke -> next check
  {
    const { context, page } = await open(browser, url);
    const probe = (n) => page.getByRole('button', { name: n }).click();
    const best = res.K1.result;
    const setFirst = async (steps) => {
      const nav = await tabTo(page, /Ajánlatkérés/);
      const keys = best ? (STRATEGIES.find((s) => s.name === best.strategy).keys(steps)) : [];
      for (const k of keys) { await page.keyboard.press(k); await page.waitForTimeout(150); }
      return nav.tabs;
    };
    await probe('Következő mentés: elavult'); await setFirst(1);
    await waitAnn(page, 'Ütközés');
    await probe('Következő mentés: elveszett válasz'); await setFirst(3);
    await waitAnn(page, 'Mentve: Ajánlatkérés', 6000);
    const before = (await axNodes(page)).filter((n) => /Beszerzés/.test(n.name)).length;
    await probe('Szerver: Éva jogának visszavonása (Beszerzés)');
    await page.waitForTimeout(600);
    const stillShown = (await axNodes(page)).filter((n) => /Beszerzés/.test(n.name)).length;
    await page.getByRole('button', { name: 'Frissítés' }).click();
    await waitAnn(page, 'nincs hozzáférésed');
    await page.waitForTimeout(500);
    const after = (await axNodes(page)).filter((n) => n.role !== 'button' && /Beszerzés/.test(n.name)).length;
    res.announcements = { sequence: await announcements(page), beszerzes_nodes_before: before, after_server_revoke_before_check: stillShown, after_next_check: after };
    await context.close();
  }
  return res;
}

const browser = await chromium.launch();
const out = { measured_at: new Date().toISOString(), chromium: browser.version(), app: null };
const { srv, url } = await serve(path.resolve(DIR));
console.error(`measuring ${APP} at ${url}`);
try { out.app = await measureApp(browser, APP, url); } catch (e) { out.app = { name: APP, error: String(e.stack ?? e) }; }
srv.close();
await browser.close();
fs.writeFileSync(OUT, JSON.stringify(out, null, 2));
console.error(`written ${OUT}`);

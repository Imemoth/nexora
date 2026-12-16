// D2 probe, TypeScript variant: plain DOM + native HTML semantics, no framework. See ../../SPEC.md.
import * as api from './mock.ts';
import type { Task, Status, Grant } from './mock.ts';

const STATUS: [Status, string][] = [['open', 'Nyitott'], ['in_progress', 'Folyamatban'], ['review', 'Ellenőrzés'], ['done', 'Kész']];
const label = (s: Status) => STATUS.find(([k]) => k === s)![1];
const $ = <K extends keyof HTMLElementTagNameMap>(tag: K, attrs: Record<string, string> = {}, ...kids: (Node | string)[]) => {
  const e = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs)) k === 'text' ? (e.textContent = v) : e.setAttribute(k, v);
  e.append(...kids); return e;
};

const main = document.getElementById('main')!;
const live = document.getElementById('live')!;
const statusLine = document.getElementById('status')!;
function say(msg: string) { statusLine.textContent = msg; live.textContent = ''; setTimeout(() => { live.textContent = msg; }, 50); }

let view: 'assigned' | 'rights' = 'assigned';
let tasks: Task[] = [];

// ------------------------------------------------------------------------------------------------- Nekem kiosztva
async function refreshAssigned(announce = true) {
  const before = new Set(tasks.map((t) => t.project));
  tasks = await api.assignedToMe();
  const after = new Set(tasks.map((t) => t.project));
  renderAssigned();
  if (announce && [...before].some((p) => !after.has(p))) say('Ehhez a projekthez már nincs hozzáférésed. A sorait eltávolítottuk.');
}

async function save(t: Task, status: Status, select: HTMLSelectElement) {
  const rid = api.newRequestId();
  say(`Mentés folyamatban: ${t.title}`);
  const attempt = async (): Promise<void> => {
    try {
      const r = await api.updateStatus(t.id, t.version, status, rid);
      Object.assign(t, r); say(`Mentve: ${t.title} – ${label(r.status)}`);
    } catch (e) {
      if (e instanceof api.NetworkError) {
        say(`Nem tudjuk, mentődött-e: ${t.title}. Újrapróbálás ugyanazzal az azonosítóval…`);
        await new Promise((r) => setTimeout(r, 1000));
        return attempt();
      }
      if (e instanceof api.ApiError && e.code === 'stale_version') {
        Object.assign(t, e.detail as Task); select.value = t.status;
        say(`Ütközés: valaki közben módosította (${t.title}). Az aktuális adatot betöltöttük, nézd át és mentsd újra.`);
      } else if (e instanceof api.ApiError && e.code === 'not_found') {
        await refreshAssigned(false);
        say('Ehhez a projekthez már nincs hozzáférésed. A sorait eltávolítottuk.');
      } else throw e;
    }
  };
  await attempt();
}

function renderAssigned() {
  const refresh = $('button', { type: 'button', text: 'Frissítés' });
  refresh.onclick = () => refreshAssigned();
  const tbody = $('tbody');
  for (const t of tasks) {
    const sel = $('select', { 'aria-label': `Állapot: ${t.title}` }) as HTMLSelectElement;
    for (const [k, l] of STATUS) sel.append($('option', { value: k, text: l }));
    sel.value = t.status;
    sel.onchange = () => save(t, sel.value as Status, sel);
    tbody.append($('tr', {}, $('th', { scope: 'row', text: t.title }), $('td', { text: t.projectName }), $('td', { text: t.due }), $('td', {}, sel)));
  }
  const table = $('table', {}, $('caption', { text: `${tasks.length} feladat` }),
    $('thead', {}, $('tr', {}, ...['Feladat', 'Projekt', 'Határidő', 'Állapot'].map((h) => $('th', { scope: 'col', text: h })))), tbody);
  main.replaceChildren($('h1', { text: 'Nekem kiosztva' }), refresh, table);
}

// ----------------------------------------------------------------------------------------------------- Projektjogok
let grants: Grant[] = []; let members: api.Member[] = [];
async function refreshRights() { ({ grants, members } = await api.projectAccess()); renderRights(); }

function confirmRevoke(g: Grant, trigger: HTMLElement) {
  const dlg = $('dialog', { 'aria-labelledby': 'dlg-title', 'aria-describedby': 'dlg-desc' }) as HTMLDialogElement;
  const cancel = $('button', { type: 'button', text: 'Mégse' });
  const ok = $('button', { type: 'button', text: 'Visszavonás' });
  dlg.append($('h2', { id: 'dlg-title', text: 'Jog visszavonása' }),
    $('p', { id: 'dlg-desc', text: `${g.name} jogát visszavonod a Beszerzés projektben.` +
      (g.openAssignment ? ' A kiosztásai megmaradnak, de hozzáférés nélkül jelölve.' : '') }), cancel, ok);
  document.body.append(dlg);
  const close = () => { dlg.close(); dlg.remove(); };
  cancel.onclick = () => { close(); trigger.focus(); };
  dlg.addEventListener('cancel', (e) => { e.preventDefault(); close(); trigger.focus(); });
  ok.onclick = async () => {
    close(); say(`Mentés folyamatban: ${g.name} jogának visszavonása`);
    await api.revoke(g.userId); await refreshRights();
    document.querySelector<HTMLElement>('#rights-table tbody button, #rights-h1')?.focus();
    say(`Mentve: ${g.name} jogát visszavontuk`);
  };
  dlg.showModal(); cancel.focus();
}

function renderRights() {
  const tbody = $('tbody');
  for (const g of grants) {
    const sel = $('select', { 'aria-label': `Jog: ${g.name}` }) as HTMLSelectElement;
    sel.append($('option', { value: 'viewer', text: 'Megtekintő' }), $('option', { value: 'editor', text: 'Szerkesztő' }));
    sel.value = g.role;
    sel.onchange = async () => { say(`Mentés folyamatban: ${g.name}`); const r = await api.setRole(g.userId, sel.value as Grant['role']); g.role = r.role; say(`Mentve: ${g.name} – ${sel.selectedOptions[0].text}`); };
    const btn = $('button', { type: 'button', text: `Visszavonás: ${g.name}` });
    btn.onclick = () => confirmRevoke(g, btn);
    tbody.append($('tr', {}, $('th', { scope: 'row', text: g.name }), $('td', { text: g.email }), $('td', {}, sel), $('td', {}, btn)));
  }
  const table = $('table', { id: 'rights-table' }, $('caption', { text: 'Jogosultak' }),
    $('thead', {}, $('tr', {}, ...['Név', 'E-mail', 'Jog', 'Művelet'].map((h) => $('th', { scope: 'col', text: h })))), tbody);
  const who = $('select', { id: 'add-who' }) as HTMLSelectElement;
  for (const m of members) who.append($('option', { value: m.userId, text: m.name }));
  const role = $('select', { id: 'add-role' }) as HTMLSelectElement;
  role.append($('option', { value: 'viewer', text: 'Megtekintő' }), $('option', { value: 'editor', text: 'Szerkesztő' }));
  const add = $('button', { type: 'submit', text: 'Jog adása' });
  const form = $('form', { 'aria-label': 'Jog adása' }, $('label', { for: 'add-who', text: 'Tag' }), who, $('label', { for: 'add-role', text: 'Jog' }), role, add);
  form.onsubmit = async (e) => { e.preventDefault(); if (!who.value) return; const name = who.selectedOptions[0].text; say(`Mentés folyamatban: ${name}`); await api.grant(who.value, role.value as Grant['role']); await refreshRights(); say(`Mentve: ${name} jogot kapott`); };
  main.replaceChildren($('h1', { id: 'rights-h1', tabindex: '-1', text: 'Projektjogok – Beszerzés' }),
    $('p', { text: 'Adminként a projekt nevét és a jogosultakat látod; a feladatokat nem.' }), table, form);
}

// --------------------------------------------------------------------------------------------------- shell + probe
function nav() {
  const mk = (id: typeof view, text: string) => {
    const a = $('a', { href: `#${id}`, text }); if (view === id) a.setAttribute('aria-current', 'page');
    a.onclick = (e) => { e.preventDefault(); view = id; show(); }; return $('li', {}, a);
  };
  document.getElementById('nav')!.replaceChildren($('ul', {}, mk('assigned', 'Nekem kiosztva'), mk('rights', 'Projektjogok')));
}
async function show() { nav(); if (view === 'assigned') await refreshAssigned(false); else await refreshRights(); }

const probeBtn = (text: string, f: () => void) => { const b = $('button', { type: 'button', text }); b.onclick = () => { f(); say(`Próba: ${text}`); }; return b; };
document.getElementById('probe')!.append(
  probeBtn('Következő mentés: elavult', api.probe.armStale), probeBtn('Következő mentés: elveszett válasz', api.probe.armLost),
  probeBtn('Szerver: Éva jogának visszavonása (Beszerzés)', api.probe.revokeEva),
  probeBtn('Alaphelyzet', () => { api.probe.reset(); tasks = []; show(); }));
show();

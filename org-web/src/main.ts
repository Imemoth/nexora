// Nexora organisation pilot: minimal web client (native HTML controls, no framework).
// Views: "Nekem kiosztva", "Projekt feladatai" (assignment), "Projektjogok" (admin). Contract: docs/architecture/org-pilot.md.
import * as api from './api.ts';
import type { Org, Project, Task, GrantRow, AdminProject, MemberRow, TaskStatus } from './api.ts';
import { h, option, say, initStatus, STATUS_LABEL, ROLE_LABEL, NO_ACCESS, unknownMsg, stillUnknownMsg, conflictMsg, errorText } from './ui.ts';

const main = document.getElementById('main')!;
const nav = document.getElementById('nav')!;
const who = document.getElementById('who')!;
initStatus(document.getElementById('status')!, document.getElementById('live')!);

type View = 'assigned' | 'tasks' | 'rights';
let view: View = 'assigned';
let org: Org | null = null;
let shown: Task[] = [];             // rows currently on screen in "Nekem kiosztva"
let tasksProject: string | null = null;
let rightsProject: string | null = null;

// ------------------------------------------------------------------------------------------------------- utilities
const titled = (t: string) => `„${t}”`;
function keepFocus(render: () => void, fallback?: () => HTMLElement | null) {
  const key = (document.activeElement as HTMLElement | null)?.dataset?.key;
  render();
  const el = key ? main.querySelector<HTMLElement>(`[data-key="${CSS.escape(key)}"]`) : null;
  (el ?? fallback?.() ?? null)?.focus();
}
function heading(text: string) { return h('h1', { id: 'view-title', tabindex: '-1', text }); }

// Escape on a changed select restores the saved value (the change is dropped, nothing is sent).
function revertOnEscape(sel: HTMLSelectElement, saved: () => string, what: string) {
  sel.addEventListener('keydown', (e) => {
    if (e.key === 'Escape' && sel.value !== saved()) { sel.value = saved(); say(`Módosítás elvetve: ${what}.`); e.stopPropagation(); }
  });
}

// One explicit save, with the pilot's save contract. Returns the server row, or null when nothing should change.
async function saveWith<T>(fn: string, args: Record<string, unknown>, what: string, retryHost: HTMLElement,
                           onNoAccess: () => Promise<void>, onConflict: (detail: any) => void): Promise<T | null> {
  say(`Mentés folyamatban: ${what}`);
  const r = await api.write<T>(fn, args, () => say(unknownMsg(what), 'warn'));
  return handle<T>(r, fn, args, what, retryHost, onNoAccess, onConflict);
}
async function handle<T>(r: api.Outcome<T>, fn: string, args: Record<string, unknown>, what: string, retryHost: HTMLElement,
                         onNoAccess: () => Promise<void>, onConflict: (detail: any) => void): Promise<T | null> {
  retryHost.replaceChildren();
  if (r.kind === 'ok') return r.data;
  if (r.kind === 'unknown') {
    say(stillUnknownMsg(what), 'warn');
    const b = h('button', { type: 'button', 'data-key': `retry-${what}`, text: `Újrapróbálás: ${what}` });
    b.onclick = async () => {
      say(`Mentés folyamatban: ${what}`);
      const again = await api.retry<T>(fn, r.sent ?? args);
      const out = await handle<T>(again, fn, args, what, retryHost, onNoAccess, onConflict);
      if (out) say(`Mentve: ${what}`, 'ok');
    };
    retryHost.append(b);
    return null;
  }
  if (r.code === 'NXG01') { await onNoAccess(); say(NO_ACCESS, 'warn'); return null; }
  if (r.code === 'NXG04') { onConflict(r.details ? JSON.parse(r.details) : null); say(conflictMsg(what), 'warn'); return null; }
  say(errorText(r.code, what), 'error');
  return null;
}

// --------------------------------------------------------------------------------------------- "Nekem kiosztva"
async function checkAssigned(announce: boolean) {
  if (!org) return;
  const r = await api.rpc<Task[]>('assigned_to_me', { p_org: org.id });
  if (r.kind !== 'ok') { if (r.kind === 'unknown') say('A frissítés nem érte el a szervert. A lista lehet, hogy elavult.', 'warn'); return; }
  const lost = shown.filter((t) => !r.data.some((n) => n.id === t.id && n.project_id === t.project_id));
  const lostProject = lost.length > 0 && lost.some((t) => !r.data.some((n) => n.project_id === t.project_id));
  shown = r.data;
  if (view === 'assigned') keepFocus(renderAssigned, () => document.getElementById('view-title'));
  if (announce && lostProject) say(NO_ACCESS, 'warn');
}

function renderAssigned() {
  const refresh = h('button', { type: 'button', 'data-key': 'refresh', text: 'Frissítés' });
  refresh.onclick = async () => { await checkAssigned(true); if (!document.getElementById('status')!.textContent?.startsWith('Ehhez')) say('Lista frissítve.'); };
  const tbody = h('tbody');
  for (const t of shown) {
    const sel = h('select', { 'aria-label': `Állapot: ${t.title}`, 'data-key': `st-${t.id}`, disabled: t.role !== 'editor' }) as HTMLSelectElement;
    for (const s of ['open', 'in_progress', 'review', 'done'] as TaskStatus[]) sel.append(option(s, STATUS_LABEL[s], s === t.status));
    revertOnEscape(sel, () => t.status, t.title);
    const retryHost = h('span');
    const save = h('button', { type: 'button', 'data-key': `save-${t.id}`, text: `Mentés: ${t.title}`, disabled: t.role !== 'editor' });
    save.onclick = async () => {
      if (sel.value === t.status) { say(`Nincs mentendő változás: ${t.title}.`); return; }
      const out = await saveWith<{ task: Task }>('task_update',
        { p_task: t.id, p_base_version: Number(t.version), p_patch: { status: sel.value } }, t.title, retryHost,
        () => checkAssigned(false),
        (cur) => { if (cur) { t.status = cur.status; t.version = cur.version; sel.value = cur.status; } });
      if (out) { t.status = out.task.status; t.version = out.task.version; say(`Mentve: ${t.title} – ${STATUS_LABEL[t.status]}`, 'ok'); }
    };
    tbody.append(h('tr', {}, h('th', { scope: 'row', text: t.title }), h('td', { text: t.project_name ?? '' }),
      h('td', { text: t.due_date ?? '–' }), h('td', {}, sel), h('td', {}, save, retryHost)));
  }
  const table = shown.length
    ? h('table', {}, h('caption', { text: `${shown.length} kiosztott feladat` }),
        h('thead', {}, h('tr', {}, ...['Feladat', 'Projekt', 'Határidő', 'Állapot', 'Művelet'].map((x) => h('th', { scope: 'col', text: x })))), tbody)
    : h('p', { text: 'Nincs neked kiosztott feladat, amelyhez hozzáférésed van.' });
  main.replaceChildren(heading('Nekem kiosztva'),
    h('p', { class: 'hint', text: 'Az állapot a választás után csak a „Mentés” gombbal kerül a szerverre. Esc elveti a nem mentett változást.' }),
    refresh, table);
}

// ------------------------------------------------------------------------------------------- "Projekt feladatai"
async function renderTasks() {
  if (!org) return;
  const pr = await api.rpc<Project[]>('my_projects', { p_org: org.id });
  if (pr.kind !== 'ok') { main.replaceChildren(heading('Projekt feladatai'), h('p', { text: 'A projektek nem tölthetők be.' })); return; }
  const projects = pr.data.filter((p) => !p.is_archived);
  if (!tasksProject || !projects.some((p) => p.id === tasksProject)) tasksProject = projects[0]?.id ?? null;
  const pick = h('select', { id: 'tasks-project', 'data-key': 'tasks-project' }) as HTMLSelectElement;
  for (const p of projects) pick.append(option(p.id, `${p.name} (${ROLE_LABEL[p.role ?? 'viewer']})`, p.id === tasksProject));
  pick.onchange = () => { tasksProject = pick.value; keepRender(); };
  const head = [heading('Projekt feladatai'), h('label', { for: 'tasks-project', text: 'Projekt' }), pick];
  if (!tasksProject) { main.replaceChildren(...head.slice(0, 1), h('p', { text: 'Nincs olyan projekt, amelyhez hozzáférésed van.' })); return; }

  const [tr, ar] = await Promise.all([
    api.rpc<{ project: Project; tasks: Task[] }>('project_tasks', { p_project: tasksProject }),
    api.rpc<GrantRow[]>('project_access', { p_project: tasksProject }),
  ]);
  if (tr.kind === 'error' && tr.code === 'NXG01') { tasksProject = null; say(NO_ACCESS, 'warn'); return renderTasks(); }
  if (tr.kind !== 'ok' || ar.kind !== 'ok') { main.replaceChildren(...head, h('p', { text: 'A feladatok nem tölthetők be.' })); return; }
  const editor = tr.data.project.role === 'editor';
  const eligible = ar.data.filter((g) => g.role === 'editor' && g.active !== false);
  const label = (id: string | null) => (id ? ar.data.find((g) => g.user_id === id)?.email ?? 'korábbi jogosult' : 'nincs');

  const tbody = h('tbody');
  for (const t of tr.data.tasks.filter((x) => x.status !== 'archived')) {
    const sel = h('select', { 'aria-label': `Felelős: ${t.title}`, 'data-key': `as-${t.id}`, disabled: !editor }) as HTMLSelectElement;
    sel.append(option('', 'nincs', !t.assignee_id));
    for (const g of eligible) sel.append(option(g.user_id, g.email ?? g.user_id, g.user_id === t.assignee_id));
    if (t.assignee_id && !eligible.some((g) => g.user_id === t.assignee_id)) sel.append(option(t.assignee_id, `${label(t.assignee_id)} (hozzáférés nélkül)`, true));
    revertOnEscape(sel, () => t.assignee_id ?? '', t.title);
    const retryHost = h('span');
    const save = h('button', { type: 'button', 'data-key': `as-save-${t.id}`, text: `Mentés: ${t.title}`, disabled: !editor });
    save.onclick = async () => {
      if (sel.value === (t.assignee_id ?? '')) { say(`Nincs mentendő változás: ${t.title}.`); return; }
      const out = await saveWith<{ task: Task }>('task_assign',
        { p_task: t.id, p_base_version: Number(t.version), p_assignee: sel.value || null }, t.title, retryHost,
        async () => { tasksProject = null; await keepRender(); },
        (cur) => { if (cur) { t.assignee_id = cur.assignee_id; t.version = cur.version; sel.value = cur.assignee_id ?? ''; } });
      if (out) { t.assignee_id = out.task.assignee_id; t.version = out.task.version; say(`Mentve: ${t.title} – felelős: ${label(t.assignee_id)}`, 'ok'); }
    };
    tbody.append(h('tr', {}, h('th', { scope: 'row', text: t.title }), h('td', { text: STATUS_LABEL[t.status] }),
      h('td', {}, sel, t.assignee_has_access === false ? h('span', { class: 'flag', text: ' hozzáférés nélkül' }) : null),
      h('td', {}, save, retryHost)));
  }
  const table = h('table', {}, h('caption', { text: `${tr.data.project.name}: ${tbody.children.length} feladat` }),
    h('thead', {}, h('tr', {}, ...['Feladat', 'Állapot', 'Felelős', 'Művelet'].map((x) => h('th', { scope: 'col', text: x })))), tbody);

  const title = h('input', { id: 'new-title', 'data-key': 'new-title', required: true, maxlength: '200', autocomplete: 'off' }) as HTMLInputElement;
  const addRetry = h('span');
  const form = h('form', { 'aria-label': 'Új feladat' }, h('label', { for: 'new-title', text: 'Új feladat címe' }), title,
    h('button', { type: 'submit', 'data-key': 'new-submit', text: 'Feladat hozzáadása' }), addRetry);
  form.onsubmit = async (e) => {
    e.preventDefault();
    const out = await saveWith<{ task: Task }>('task_create', { p_project: tasksProject, p_input: { title: title.value } }, title.value, addRetry,
      async () => { tasksProject = null; await keepRender(); }, () => {});
    if (out) { const name = out.task.title; await keepRender(); say(`Mentve: új feladat ${titled(name)}`, 'ok'); }
  };
  main.replaceChildren(...head,
    h('p', { class: 'hint', text: 'Felelős csak a projekt aktív Szerkesztője lehet; a kiosztás nem ad hozzáférést. A változás csak a „Mentés” gombbal megy el.' }),
    table, editor ? form : h('p', { text: 'Megtekintő vagy: feladatot nem adhatsz hozzá és nem oszthatsz ki.' }));
}
async function keepRender() {
  const key = (document.activeElement as HTMLElement | null)?.dataset?.key;
  if (view === 'tasks') await renderTasks(); else if (view === 'rights') await renderRights();
  const el = key ? main.querySelector<HTMLElement>(`[data-key="${CSS.escape(key)}"]`) : null;
  (el ?? document.getElementById('view-title'))?.focus();
}

// ------------------------------------------------------------------------------------------------- "Projektjogok"
async function renderRights() {
  if (!org) return;
  const [pr, mr] = await Promise.all([
    api.rpc<AdminProject[]>('admin_projects', { p_org: org.id }), api.rpc<MemberRow[]>('admin_members', { p_org: org.id }),
  ]);
  if (pr.kind !== 'ok' || mr.kind !== 'ok') { main.replaceChildren(heading('Projektjogok'), h('p', { text: 'Csak admin láthatja.' })); return; }
  const projects = pr.data;
  if (!rightsProject || !projects.some((p) => p.id === rightsProject)) rightsProject = projects[0]?.id ?? null;
  const p = projects.find((x) => x.id === rightsProject);
  const pick = h('select', { id: 'rights-project', 'data-key': 'rights-project' }) as HTMLSelectElement;
  for (const x of projects) pick.append(option(x.id, x.name, x.id === rightsProject));
  pick.onchange = () => { rightsProject = pick.value; keepRender(); };
  if (!p) { main.replaceChildren(heading('Projektjogok'), h('p', { text: 'Nincs projekt.' })); return; }
  const email = (id: string) => mr.data.find((m) => m.user_id === id)?.email ?? id;

  const tbody = h('tbody');
  for (const g of p.grants) {
    const name = email(g.user_id);
    const sel = h('select', { 'aria-label': `Jog: ${name}`, 'data-key': `role-${g.user_id}` }) as HTMLSelectElement;
    sel.append(option('viewer', ROLE_LABEL.viewer, g.role === 'viewer'), option('editor', ROLE_LABEL.editor, g.role === 'editor'));
    revertOnEscape(sel, () => g.role, name);
    const retryHost = h('span');
    const save = h('button', { type: 'button', 'data-key': `role-save-${g.user_id}`, text: `Mentés: ${name}` });
    save.onclick = async () => {
      if (sel.value === g.role) { say(`Nincs mentendő változás: ${name}.`); return; }
      const out = await saveWith<{ grant: GrantRow }>('admin_grant', { p_project: p.id, p_user: g.user_id, p_role: sel.value }, name, retryHost,
        () => keepRender(), () => keepRender());
      if (out) { g.role = sel.value as GrantRow['role']; say(`Mentve: ${name} – ${ROLE_LABEL[g.role]}`, 'ok'); }
    };
    const revoke = h('button', { type: 'button', 'data-key': `revoke-${g.user_id}`, text: `Visszavonás: ${name}` });
    revoke.onclick = () => confirmRevoke(p, g, name, revoke);
    tbody.append(h('tr', {}, h('th', { scope: 'row', text: name }),
      h('td', { text: g.self_granted ? 'önjogadás (naplózva)' : '' }), h('td', {}, sel), h('td', {}, save, ' ', revoke, retryHost)));
  }
  const table = h('table', { id: 'rights-table' }, h('caption', { text: `${p.name}: ${p.grants.length} jogosult` }),
    h('thead', {}, h('tr', {}, ...['Felhasználó', 'Megjegyzés', 'Jog', 'Művelet'].map((x) => h('th', { scope: 'col', text: x })))), tbody);

  const candidates = mr.data.filter((m) => m.status === 'active' && !p.grants.some((g) => g.user_id === m.user_id));
  const whoSel = h('select', { id: 'add-who', 'data-key': 'add-who' }) as HTMLSelectElement;
  for (const m of candidates) whoSel.append(option(m.user_id, `${m.email ?? m.user_id}${m.user_id === api.current()?.userId ? ' (te – önjogadás)' : ''}`));
  const roleSel = h('select', { id: 'add-role', 'data-key': 'add-role' }) as HTMLSelectElement;
  roleSel.append(option('viewer', ROLE_LABEL.viewer, true), option('editor', ROLE_LABEL.editor));
  const addRetry = h('span');
  const form = h('form', { 'aria-label': 'Jog adása' }, h('label', { for: 'add-who', text: 'Tag' }), whoSel,
    h('label', { for: 'add-role', text: 'Jog' }), roleSel, h('button', { type: 'submit', 'data-key': 'add-submit', text: 'Jog adása' }), addRetry);
  form.onsubmit = async (e) => {
    e.preventDefault();
    if (!whoSel.value) return;
    const name = email(whoSel.value);
    const out = await saveWith<{ grant: GrantRow }>('admin_grant', { p_project: p.id, p_user: whoSel.value, p_role: roleSel.value }, name, addRetry,
      () => keepRender(), () => keepRender());
    if (out) { await keepRender(); say(`Mentve: ${name} – ${ROLE_LABEL[roleSel.value]} jogot kapott`, 'ok'); }
  };
  main.replaceChildren(heading(`Projektjogok – ${p.name}`), h('label', { for: 'rights-project', text: 'Projekt' }), pick,
    h('p', { class: 'hint', text: 'Adminként a projekt nevét és a jogosultakat látod; a feladatokat nem. A jog csak a „Mentés” gombbal változik; Esc elveti a nem mentett választást.' }),
    table, candidates.length ? form : h('p', { text: 'Minden aktív tagnak van már joga ebben a projektben.' }));
}

async function confirmRevoke(p: AdminProject, g: GrantRow, name: string, trigger: HTMLElement) {
  const pre = await api.rpc<{ role: string | null; has_open_assignment: boolean }>('admin_revoke_preview', { p_project: p.id, p_user: g.user_id });
  const open = pre.kind === 'ok' && pre.data.has_open_assignment;
  const cancel = h('button', { type: 'button', text: 'Mégse' });
  const ok = h('button', { type: 'button', class: 'danger', text: 'Visszavonás' });
  const dlg = h('dialog', { 'aria-labelledby': 'dlg-title', 'aria-describedby': 'dlg-desc' },
    h('h2', { id: 'dlg-title', text: 'Jog visszavonása' }),
    h('p', { id: 'dlg-desc', text: `${name} jogát visszavonod a(z) ${p.name} projektben.` +
      (open ? ' Van nyitott kiosztása: az megmarad, de hozzáférés nélkül jelölve.' : '') }),
    h('div', { class: 'buttons' }, cancel, ok)) as HTMLDialogElement;
  document.body.append(dlg);
  const close = () => { dlg.close(); dlg.remove(); };
  const back = () => { close(); trigger.focus(); say(`Visszavonás megszakítva: ${name}.`); };
  cancel.onclick = back;
  dlg.addEventListener('cancel', (e) => { e.preventDefault(); back(); });
  ok.onclick = async () => {
    close();
    const retryHost = h('span');
    const out = await saveWith<unknown>('admin_revoke', { p_project: p.id, p_user: g.user_id }, `${name} jogának visszavonása`, retryHost,
      () => keepRender(), () => keepRender());
    await renderRights();
    if (retryHost.childElementCount) main.append(retryHost);
    const next = main.querySelector<HTMLElement>('#rights-table tbody button[data-key^="revoke-"]') ?? document.getElementById('view-title');
    next?.focus();
    if (out !== null) say(`Mentve: ${name} jogát visszavontuk.`, 'ok');
  };
  dlg.showModal();
  cancel.focus();
}

// -------------------------------------------------------------------------------------------------- shell + login
function renderNav() {
  const items: [View, string][] = [['assigned', 'Nekem kiosztva'], ['tasks', 'Projekt feladatai']];
  if (org?.role === 'admin') items.push(['rights', 'Projektjogok']);
  nav.replaceChildren(h('ul', {}, ...items.map(([id, text]) => {
    const a = h('a', { href: `#${id}`, text, 'aria-current': view === id ? 'page' : undefined });
    a.onclick = (e) => { e.preventDefault(); go(id); };
    return h('li', {}, a);
  })));
}
async function go(v: View) {
  view = v; renderNav();
  if (v === 'assigned') { await checkAssigned(false); renderAssigned(); }
  else if (v === 'tasks') await renderTasks();
  else await renderRights();
  document.getElementById('view-title')?.focus();
}

function renderLogin(message = '') {
  nav.replaceChildren(); who.replaceChildren(); org = null; shown = [];
  const email = h('input', { id: 'email', type: 'email', autocomplete: 'username', required: true }) as HTMLInputElement;
  const pw = h('input', { id: 'password', type: 'password', autocomplete: 'current-password', required: true }) as HTMLInputElement;
  const form = h('form', { 'aria-labelledby': 'view-title', class: 'login' },
    h('label', { for: 'email', text: 'E-mail' }), email, h('label', { for: 'password', text: 'Jelszó' }), pw,
    h('button', { type: 'submit', text: 'Belépés' }));
  form.onsubmit = async (e) => {
    e.preventDefault();
    const err = await api.signIn(email.value, pw.value);
    if (err) { say(err, 'error'); pw.focus(); return; }
    await afterLogin();
  };
  main.replaceChildren(heading('Belépés – Nexora szervezeti pilot (helyi teszt)'), form);
  if (message) say(message);
  email.focus();
}
async function afterLogin() {
  const s = api.current()!;
  const out = h('button', { type: 'button', text: 'Kilépés' });
  out.onclick = () => api.signOut();
  who.replaceChildren(h('span', { text: `Bejelentkezve: ${s.email}` }), ' ', out);
  const r = await api.rpc<Org[]>('my_orgs', {});
  org = r.kind === 'ok' ? r.data[0] ?? null : null;
  if (!org) { main.replaceChildren(heading('Nincs szervezet'), h('p', { text: 'Ez a fiók egyetlen szervezetnek sem aktív tagja.' })); return; }
  say(`Belépve: ${s.email}, ${org.name} (${org.role === 'admin' ? 'admin' : 'tag'}).`);
  await go('assigned');
}

// The open view is emptied at the latest at the next successful permission check: on every refresh, on returning
// to the tab, and every 30 seconds.
setInterval(() => { if (api.current() && view === 'assigned') checkAssigned(true); }, 30000);
document.addEventListener('visibilitychange', () => { if (!document.hidden && api.current() && view === 'assigned') checkAssigned(true); });

await api.init(() => renderLogin('Kiléptél.'));
renderLogin();

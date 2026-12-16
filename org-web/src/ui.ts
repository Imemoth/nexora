// Small DOM helpers and the single status line + polite live region every view reports through.

export function h<K extends keyof HTMLElementTagNameMap>(tag: K, attrs: Record<string, string | boolean | undefined> = {},
                                                        ...kids: (Node | string | null | undefined | false)[]) {
  const e = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs)) {
    if (v === undefined || v === false) continue;
    if (k === 'text') e.textContent = String(v);
    else e.setAttribute(k, v === true ? '' : v);
  }
  for (const k of kids) if (k !== null && k !== undefined && k !== false) e.append(k);
  return e;
}

export function option(value: string, text: string, selected = false) {
  const o = h('option', { value, text });
  o.selected = selected;
  return o;
}

let line: HTMLElement; let live: HTMLElement; let timer: number | undefined;
export function initStatus(statusLine: HTMLElement, liveRegion: HTMLElement) { line = statusLine; live = liveRegion; }

// Shown AND announced. The live region is cleared first so that the same text is announced again.
export function say(msg: string, kind: 'info' | 'ok' | 'warn' | 'error' = 'info') {
  line.textContent = msg;
  line.dataset.kind = kind;
  live.textContent = '';
  window.clearTimeout(timer);
  timer = window.setTimeout(() => { live.textContent = msg; }, 60);
}

export const STATUS_LABEL: Record<string, string> = {
  open: 'Nyitott', in_progress: 'Folyamatban', review: 'Ellenőrzés', done: 'Kész', archived: 'Archivált',
};
export const ROLE_LABEL: Record<string, string> = { viewer: 'Megtekintő', editor: 'Szerkesztő' };

export const NO_ACCESS = 'Ehhez a projekthez már nincs hozzáférésed. A sorait eltávolítottuk.';
export const unknownMsg = (what: string) => `Nem tudjuk, mentődött-e: ${what}. Újrapróbálás ugyanazzal az azonosítóval…`;
export const stillUnknownMsg = (what: string) =>
  `Továbbra sem tudjuk, mentődött-e: ${what}. Nem jelezzük sem sikernek, sem hibának. Az „Újrapróbálás” gomb ugyanazt a kérést küldi újra.`;
export const conflictMsg = (what: string) =>
  `Ütközés: valaki közben módosította (${what}). Az aktuális adatot betöltöttük, nézd át és mentsd újra.`;

// Human text for a refused write. NXG01 is handled by the caller (it empties views).
export function errorText(code: string, what: string): string {
  switch (code) {
    case 'NXG02': return `Nincs jogod ehhez a művelethez: ${what}.`;
    case 'NXG03': return 'Csak a projekt aktív Szerkesztője lehet felelős. A kiosztás nem ad hozzáférést.';
    case 'NXG05': return 'Ez a kérés már más tartalommal elment. Töltsd újra az oldalt.';
    case 'NXG06': return 'A kérés túl régi, nem küldtük el újra. Töltsd újra az oldalt, és ha kell, mentsd újra.';
    case 'NXG07': return `Érvénytelen adat: ${what}.`;
    case 'NXG08': return 'Az utolsó aktív admin nem vonható vissza.';
    case 'NXG10': return 'A projekt archivált, csak olvasható.';
    default: return `A mentés nem sikerült (${code}): ${what}.`;
  }
}

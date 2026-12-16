# D2 probe: one interaction spec, two implementations

Throw-away measurement probe for decision D2 (web technology of the organisation mode). **Not product UI, never merged.**
Both implementations (`ts/` and `flutter/`) build exactly this spec on the same in-memory mock (no network, no
Supabase). The server contract they imitate is `docs/architecture/org-pilot.md` on branch `claude/project-thread-5kxvji`.

## Mock server (identical in both)

* Every call takes 250 ms. Data: organisation "Alfa Kft. (teszt)", signed-in user Éva (member, editor of Beszerzés and
  Raktár), 8 tasks assigned to her; project Beszerzés with grantees Anna (editor, open assignment), Éva (editor),
  Dani (viewer), and members without a right: Bence, Csilla.
* Writes carry `base_version` and a `request_id`; the server stores the result per request id and replays it.
* Probe controls arm the NEXT write or change server state:
  * **stale**: another user changed the row first: the write answers `stale_version` with the current row.
  * **lost**: the server applies the write but the answer is lost: the client sees a network error.
  * **revoke**: Éva's right on Beszerzés is revoked on the server: every later call on that project answers `not_found`.
  * **reset**: back to the start data.

## Save states (shown in a status line AND announced through a polite live region)

| State | Text |
|---|---|
| saving | `Mentés folyamatban: <cím>` |
| saved | `Mentve: <cím> – <új érték>` |
| conflict | `Ütközés: valaki közben módosította (<cím>). Az aktuális adatot betöltöttük, nézd át és mentsd újra.` |
| unknown | `Nem tudjuk, mentődött-e: <cím>. Újrapróbálás ugyanazzal az azonosítóval…` (then the retry's outcome) |
| no_access | `Ehhez a projekthez már nincs hozzáférésed. A sorait eltávolítottuk.` |
| read_only | `Csak olvasási jogod van ebben a projektben.` |

An unknown result is never shown as saved or failed: the client retries once after 1 s with the same request id and
shows that outcome.

## View 1: "Nekem kiosztva"

* Top navigation (two entries): "Nekem kiosztva", "Projektjogok".
* `h1` "Nekem kiosztva", a "Frissítés" button, then a table: columns Feladat, Projekt, Határidő, Állapot.
* Each row's Állapot is a select (Nyitott, Folyamatban, Ellenőrzés, Kész); changing it saves immediately.
* Keyboard: Tab order nav → Frissítés → each row's status select → probe controls.
* Revocation: the rows of a revoked project stay until the next successful permission check (Frissítés, or the next
  write on that project); that check removes them and announces `no_access`.

## View 2: "Projektjogok – Beszerzés" (admin)

* `h1` "Projektjogok – Beszerzés", a note "Adminként a projekt nevét és a jogosultakat látod; a feladatokat nem."
* Table: Név, E-mail, Jog (select: Megtekintő, Szerkesztő), Művelet ("Visszavonás: <név>" button).
* Revoke opens a modal dialog (title "Jog visszavonása", text names the person and, if they have an open assignment,
  says "A kiosztásai megmaradnak, de hozzáférés nélkül jelölve."), buttons "Mégse" / "Visszavonás". Focus goes into
  the dialog and returns to the table afterwards. Escape cancels.
* Add form: select "Tag" (members without a right), select "Jog", button "Jog adása".

## Probe controls (both views, after the main content)

Group "Próbavezérlő" with buttons: "Következő mentés: elavult", "Következő mentés: elveszett válasz",
"Szerver: Éva jogának visszavonása (Beszerzés)", "Alaphelyzet".

## What is measured (`measure/measure.mjs`, Playwright + Chromium)

1. First load: bytes transferred, request count, time until the `h1` is in the accessibility tree; cold cache, local
   static server; unthrottled and throttled (1.6 Mbit/s, 150 ms RTT, 4x CPU).
2. Keyboard: the exact Tab sequence as the accessibility tree reports the focused node (role + name), the number of key
   presses per task: (K1) set the 2nd task to Kész; (K2) set Dani to Szerkesztő; (K3) revoke Anna via the dialog and
   come back; (K4) Escape closes the dialog and focus returns to the trigger.
3. Accessibility tree: roles present (table, row, columnheader, cell, combobox, button, dialog, heading, navigation),
   interactive nodes without a name, whether the select exposes its value.
4. Announcements: every live-region text in order for saved, conflict, unknown→retry, revoke→refresh.

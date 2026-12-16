# Nexora organisation pilot: web client (DEVELOPMENT/TEST only)

Minimal web client for the organisation pilot (`supabase/migrations/20261216200000_nexora_org_pilot.sql`,
`docs/architecture/org-pilot.md`). TypeScript, native HTML controls, no framework (owner decision D2, 2026-12-16).
**Local and CI only: no hosting, no hosted Supabase project, no deploy.** The personal Windows app is not touched.

Views: **Nekem kiosztva** (status change), **Projekt feladatai** (assignment), **Projektjogok** (admin: grant, change,
revoke). Every change goes out only with an explicit **Mentés** button (or "Jog adása" / the revoke dialog):
moving through a select with the arrow keys sends nothing, and Esc drops an unsaved choice.

Save contract: a lost answer is shown as "Nem tudjuk, mentődött-e", retried with the same request id, and never shown
as success or failure until the server answers; a stale version is a conflict with reload; an open view is emptied at
the latest at the next successful permission check (refresh, returning to the tab, every 30 s, or the next write).

## Run it locally (Windows, macOS or Linux; needs Docker, Node 22+ and the Supabase CLI)

```sh
# 1. a disposable local stack (in an empty working folder of your choice, NOT linked to any hosted project)
supabase init
supabase start -x studio,imgproxy,mailpit,edge-runtime,logflare,vector,storage-api,realtime,postgres-meta,supavisor
supabase status -o env            # note API_URL and ANON_KEY (local demo values)

# 2. in this repository
cd org-web
npm ci
npm run build
node scripts/load-migrations.mjs  # bootstrap + every migration into the LOCAL stack (127.0.0.1:54322)
# PowerShell: $env:ORG_API_URL="http://127.0.0.1:54321"; $env:ORG_ANON_KEY="<ANON_KEY>"; npm run dev
ORG_API_URL=http://127.0.0.1:54321 ORG_ANON_KEY=<ANON_KEY> npm run dev
# 3. in a second terminal: two test accounts + demo organisation (passwords printed, also in .local/test-accounts.txt)
npm run seed
```

Open http://127.0.0.1:5180/ in two separate browser profiles (or one normal and one private window): the admin account
and the member account.

Without Docker (what the cloud test environment did): a local PostgreSQL with the bootstrap and migrations, a PostgREST
binary, and `dev/local-auth.mjs` as a stand-in for Supabase Auth (HS256 tokens with the local PostgREST secret); then
`ORG_REST_URL=... ORG_AUTH_URL=... npm run dev`. CI uses the real Supabase Auth (`.github/workflows/org-web-e2e.yml`).

## Tests

`npm run e2e` (with the gateway started with `ORG_DEV_FAULTS=1` and a fresh `npm run seed`): two browser contexts walk
through grant -> assignment -> status change (with a lost answer) -> revocation and check the requests, the live-region
announcements, the focus and the database.

## Manual NVDA check (not automated; record PASS / FAIL / NOT RUN)

Windows + NVDA + Chrome or Edge, keyboard only, the two accounts above:

1. Éva, Nekem kiosztva: Tab to "Állapot: …", NVDA reads name, "combo box" and the value; arrows change the value and
   nothing is announced as saved; Tab to "Mentés: …", Enter: NVDA reads "Mentve: … – <új állapot>".
2. Admin, Projektjogok: change a "Jog: …" select, press Esc: "Módosítás elvetve" is read and the old value is back;
   change again, "Mentés: …": "Mentve: … – Szerkesztő".
3. Admin, "Visszavonás: …": the dialog title and text are read, focus is on "Mégse"; Esc: focus is back on the
   "Visszavonás: …" button and "Visszavonás megszakítva" is read; again, Tab to "Visszavonás", Enter: "Mentve: … jogát
   visszavontuk", focus on the next revoke button or the heading.
4. Unknown result (gateway started with ORG_DEV_FAULTS=1; in a terminal: `curl -X POST http://127.0.0.1:5180/__dev/drop-next-write`),
   then save a status: NVDA reads "Nem tudjuk, mentődött-e: …", then the outcome.
5. After the admin revokes Éva: in Éva's window press "Frissítés" (or save): "Ehhez a projekthez már nincs
   hozzáférésed. A sorait eltávolítottuk." is read and the rows are gone.

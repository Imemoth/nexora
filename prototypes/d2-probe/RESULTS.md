# D2-próba: mérési eredmények (2026-12-16)

Eldobható próba, nem termékfelület, nem merge-elendő. Specifikáció: `SPEC.md`. Nyers adatok:
`measure/results/typescript.json`, `measure/results/flutter_web.json`. Mérőszkript: `measure/measure.mjs`.

Környezet: Linux konténer, Chromium 158 (Playwright), Flutter 3.47.9 (`flutter build web --release
--no-web-resources-cdn`, CanvasKit), TypeScript 5.9 + esbuild, natív DOM, keretrendszer nélkül. Helyi statikus szerver gzip-pel.
Mindkét változat ugyanazt a mock szervert valósítja meg (250 ms késleltetés).

**Képernyőolvasó:** valódi NVDA nem futtatható a konténerben. A mérés a Chromium saját akadálymentességi fáját
olvassa (CDP `Accessibility.getFullAXTree`), ugyanazt, amit az NVDA, a JAWS és a Narrátor Windows alatt UIA/IA2-n át
kap. Ez közelítés, nem NVDA-beszéd: a végső döntés előtt egy rövid, kézi NVDA-próba Windows-on ajánlott.

## Számok

| Mérés | TypeScript (DOM) | Flutter web |
|---|---|---|
| Átvitt bájt első betöltéskor (gzip) | **4 636 B**, 3 kérés | **2 835 081 B**, 9 kérés (CanvasKit wasm + main.dart.js) |
| Címsor megjelenik az akadálymentességi fában, medián 5 hideg betöltésből | 338 ms | 935 ms |
| Ugyanez lassított hálózaton (1,6 Mbit/s, 150 ms RTT, 4x CPU) | **685 ms** | **16 587 ms** |
| Táblázat: table / columnheader / rowheader | igen / igen / igen | igen / igen / **nem** |
| Állapotválasztó szerepe a fában | `combobox`, név + aktuális érték („Állapot: … = Nyitott”) | **`cell`** („Állapot: … Nyitott”): nem látszik vezérlőnek |
| Navigáció tájékozódási pont | `navigation`, `link` + aria-current | nincs; két `button` |
| Jog adása űrlap: vezérlők neve | „Tag”, „Jog” (címkéhez kötve) | „Bence”, „Megtekintő” (csak az érték; a címke nincs hozzákötve) |
| Megerősítő párbeszéd | `dialog` „Jog visszavonása”, leírás a fában | `alertdialog` **név nélkül** |
| Tab-sorrend (1. nézet, 16 lenyomás) | determinisztikus, minden vezérlő egyszer | ismétlődő és kihagyott elemek (pl. „Leltár” kétszer, „Raklaphelyek” kimarad) |
| K1: 2. feladat → Kész, billentyűk | 8 (5 Tab + 3 nyíl) | 10 (5 Tab + Enter, 3 nyíl, Enter) |
| K2: Dani → Szerkesztő, billentyűk | 8 | 8 (Szóköz nyit; Enter nem) |
| K3: Anna jogának visszavonása billentyűzettel | sikerült, fókusz a címsorra tér vissza | **nem sikerült**: 40 Tab alatt sem ért a „Visszavonás: Anna” gombra (K4-ben 2 Tab elég volt: a fókusz kiinduló helye nem stabil) |
| K4: Escape bezárja, fókusz vissza a gombra | igen | igen |
| Mentési állapotok bemondása (élő régió) | mind a 4 eset helyes sorrendben | mind a 4 eset helyes sorrendben |
| Visszavonás után a nyitott nézet | sorok a következő sikeres ellenőrzésig maradnak, utána törlődnek + bemondás | ugyanígy |

A „Mentés folyamatban → Ütközés → Nem tudjuk, mentődött-e → Mentve → Nincs hozzáférésed” sorozat mindkettőben
pontosan a specifikáció szerint jelent meg; az ismeretlen eredményt egyik sem mutatta sikernek vagy hibának.

## Mindkét oldalon talált hiba (a termékben javítandó, nem technológiafüggő)

* TS: a natív `select` nyíllal azonnal vált értéket, így automatikus mentésnél a köztes értékek is mentődnek (K1: 2
  mentés, és a második a saját első mentésével ütközött). Termékben: soronként egyszerre egy mentés, vagy mentés
  csak a választás lezárásakor.
* Flutter: a Material `DropdownButton` a `DataTable` cellájában beleolvad a cellába. Javítható saját `Semantics`
  munkával, de ez minden vezérlőnél külön munka és külön teszt.

## Ajánlás (D2)

**TypeScript (natív DOM) a szervezeti webes felülethez.** A mért különbség nem ízlés kérdése:
600-szor kevesebb letöltés, lassított hálózaton 0,7 s kontra 16,6 s az első használható képig, és a böngésző saját
szerepei (combobox értékkel, sorfejléc, navigáció, névvel ellátott párbeszéd, stabil Tab-sorrend) külön munka nélkül
megvannak. A Flutter web ugyanazokkal a Material elemekkel négy ponton adott rosszabb vagy hiányos
akadálymentességi fát, és a billentyűzetes visszavonás egyszer nem volt elvégezhető.

Ellenérv: a TS második felületi technológia a Flutter asztali app mellett, és kevés közös kód marad (a repó
felmérése szerint eleve csak a téma és a domain-fájlok lennének újrahasznosíthatók a Flutter weben is). A repóban
már van Node/TS (`api/`), így új eszközlánc nem kell. Ami megváltoztatná: ha a szervezeti felületnek a meglévő
asztali képernyőkkel egy kódbázisban kellene maradnia, vagy ha egy valódi NVDA-próba a Flutter oldalt jelentősen
jobbnak mutatná.

Keretrendszerről (React, Svelte stb.) ez a próba nem dönt: natív DOM-ot mért; egy keretrendszer tipikusan
néhány tíz kB-ot tesz hozzá, ami a különbség nagyságrendjén nem változtat.

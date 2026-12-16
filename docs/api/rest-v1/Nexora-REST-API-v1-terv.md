# Nexora REST API v1
## Műszaki terv és bővítési útvonal

**Állapot:** fejlesztői átadásra kész terv, nem telepített szolgáltatás. 2026. december 13.  
**Vizsgált alap:** [Nexora Phase 5, `b6de9cf`](https://github.com/Imemoth/nexora/tree/b6de9cf5d1da11a0d40689888f4ff46fd7c70252). A Phase 5 lezárása külön feladat.  
**Kísérő fájl:** `Nexora-REST-API-v1.openapi.json`, OpenAPI 3.1.1. A benne szereplő alapcím minta, nem élő API.

## 1. Cél és hatókör

A Nexora egy általános HTTP/JSON API-t ad projektekhez, feladatokhoz és alfeladatokhoz. Egyetlen hitelesített GET-tel, kérésbody nélkül lekérhető például a nyitott feladatlista vagy egy adott feladat. Ugyanazt a szerződést használhatja a curl, Postman, saját alkalmazás, Make vagy bármely más HTTP-kliens. A gépnek nem kell futnia, hogy az API az elérhető szerveroldali adatot olvassa vagy írja; a szinkronos Windows-app a következő sikeres szinkronnál kapja meg az új szerverállapotot.

Az API **csak a szinkronizált adatot** látja. A kizárólag helyi feladat, a még fel nem küldött szerkesztés és az eszközön tárolt emlékeztető nem része a szerver API-nak. V1-ben az erőforrás egyszemélyes tulajdonú; nincs megosztott workspace, éles felhasználó, publikus adat vagy anonim projektelérés. Az „összes metódus” itt az adott erőforráshoz értelmes REST-műveleteket jelenti, nem minden létező HTTP-metódust.

## 2. Végpontok

| Útvonal | GET / HEAD | POST | PUT | PATCH | DELETE |
|---|---|---|---|---|---|
| `/v1/projects` | Projektlista | Új projekt | – | – | – |
| `/v1/projects/{project_id}` | Egy projekt | – | Teljes írható tartalom | Csak megadott mezők | Üres projekt logikai törlése |
| `/v1/tasks` | Feladatlista | Új feladat vagy alfeladat | – | – | – |
| `/v1/tasks/{task_id}` | Egy feladat | – | Teljes írható tartalom | Csak megadott mezők | Élő gyermek nélküli feladat logikai törlése |

- Egységes `/v1` előtag, többes számú főnevek, kötőjel nélküli snake_case JSON-mezők. Egy erőforráshoz egy kanonikus útvonal. Például egy projekt feladatai: `GET /v1/tasks?project_id=…`, külön, párhuzamos útvonal nélkül.
- **GET:** `200 OK`, JSON. A részlet az `ETag` fejlécet is megadja. GET-hez nincs body. **HEAD:** a megfelelő GET státusza és fejlécei, de nincs body, hiba esetén sem.
- **POST:** `201 Created`, teljes létrehozott objektum, `Location` a kanonikus végpontra és `ETag`. A szerver rendel UUID-t és alapértékeket.
- **PUT:** csak már létező erőforrást ír. Az összes módosítható mező kötelező (a nullázható mező explicit nullt is fogad). Hiányzó mező `422`, ismeretlen vagy nem látható ID `404`. Nincs upsert.
- **PATCH:** `application/json` részmező-objektum, legalább egy mezővel. Kihagyott mező marad; explicit `null` csak nullázható mezőnél. A dátum/idő együttmozgása a lent rögzített kivétel. Egyetlen hibás mezőnél semmi nem mentődik. PUT/PATCH: `200` és teljes eredmény. PATCH után van `ETag`; PUT után az új tag külön GET/HEAD-del kérhető, mert a szerver normalizálja a bemenetet és saját mezőket állít elő. Lásd [RFC 9110 §9.3.4](https://www.rfc-editor.org/rfc/rfc9110.html#section-9.3.4). Normalizálás utáni, változatlan érvényes kérés nem növeli a verziót.
- **DELETE:** `204` és nincs body. Megmarad a belső tombstone, a publikus GET utána `404`. Nem állít helyre törölt rekordot. Ha élő gyerek vagy projektbeli feladat van, `409 resource_not_empty`. Az utolsó megmaradt projekt törlése üresen is `409 last_project`, egyezően a [desktop felületével](https://github.com/Imemoth/nexora/blob/b6de9cf/lib/app/sidebar_nav.dart). Egy friss, még nulla projekttel rendelkező fiók olvasható és létrehozhatja az első projektjét. Az API ezzel szándékosan szigorúbb a meglévő, jóváhagyott desktopos fatörlésnél.
- **Lomtár (desktop Trash, ADR 0005):** a lomtárazott (`trashed_at` kitöltött) projekt vagy feladat az API számára ugyanolyan láthatatlan, mint a tombstone: GET/HEAD `404`, a listákban nem szerepel, PUT/PATCH/DELETE `404` és a sor változatlan marad, nem jön létre új feladat lomtárazott projektben (`404`) vagy lomtárazott szülő alatt (`422 invalid_reference`), és élő feladat sem mozgatható lomtárazott szülő alá. Az API sosem állítja be és sosem törli a `trashed_at` mezőt: REST-írás nem éleszt fel lomtárazott elemet, és nem is lomtároz. A visszaállítás kizárólag a desktop művelete; visszaállítás után az elem ugyanazzal az azonosítóval, de új `version`-nel (új ETaggel) újra elérhető. A **DELETE nem alakul át** visszaállítható törléssé: élő elemre továbbra is végleges tombstone (`deleted_at`), amelyet a desktop sem tud visszaállítani. Lomtárazott tartalom tartalomnak számít: a csak lomtárazott feladatot vagy alfeladatot tartalmazó projekt/feladat törlése `409 resource_not_empty`; az utolsó törlés/lomtár-mentes projekt védelme (`last_project`) a lomtárazott projekteket nem számítja élőnek. Lomtárazott elem véglegesítése (purge) a desktop `delete` művelete, nem a REST DELETE. Migráció: `20261216100000_nexora_api_trash.sql` (a Lomtár-migráció után).
- **OPTIONS:** mind a négy útvonalon `204` + pontos `Allow`; body nélkül. Az engedélyezett böngészős preflight nem kér Bearer tokent és nem ad vissza erőforrási adatot. CORS csak jóváhagyott eredethez. Engedélyezett böngészős kérésfejlécek: `Authorization`, `Content-Type`, `If-Match`, `Idempotency-Key`; a kliensnek kiolvasható válaszfejlécek közé tartozik az `ETag`, `Location`, `X-Request-ID`, `Retry-After` és `Idempotency-Replayed`. Nem támogatott metódus: `405` + `Allow`.

## 3. Erőforrások és mezők

Minden részletobjektumban a szerver adja az `id`, `version`, `created_at`, `updated_at` mezőt. Az azonosító kanonikus, kisbetűs UUIDv4; az audit-időpontok UTC RFC 3339. A `version` a belső bigint decimális **sztringként** kiadva, hogy JavaScriptben se vesszen el a pontossága. Az íráshoz ezt nem kell a JSON-ba tenni. `owner_id`, belső szinkronkurzor, mezőverziók és tombstone-adatok nem publikus mezők. Ismeretlen vagy csak olvasható bemeneti mező: `422`.

| Erőforrás | Írható mező | Szabály és POST-alapérték |
|---|---|---|
| Projekt | `name` | Kötelező, trim után 1–200 UTF-16 kódegység. |
| Projekt | `sort_order` | Egész szám 0–2 147 483 647. Kihagyva a következő hely a tulajdonos projektjei között; egyenlő sorrendet ID dönt el. |
| Feladat | `project_id` | POST-ban kötelező, utána változtathatatlan és PUT/PATCH mezőként nem küldhető. |
| Feladat | `title` | Kötelező, trim után 1–200 UTF-16 kódegység, egyezően a Dart validátorral. |
| Feladat | `parent_id` | UUID vagy null. Kihagyva null, azaz gyökérfeladat. A szülő élő, azonos projekten belüli feladat legyen; önhivatkozás és kör tilos. Archivált szülő alá új gyerek nem kerülhet. |
| Feladat | `notes` | Sztring; kihagyva üres sztring. Javasolt bemeneti korlát: 16 000 UTF-16 egység. A már tárolt régebbi szöveget az API nem csonkolja. |
| Feladat | `status` | `open`, `in_progress`, `review`, `done`, `archived`; alapból `open`. A szülő és a gyerek státusza külön; a státusz átállítása nem kaszkádol. |
| Feladat | `priority` | `none`, `low`, `medium`, `high`; alapból `none`. |
| Feladat | `due_date` | Valós naptári dátum `YYYY-MM-DD` vagy null. Alapból null. |
| Feladat | `due_time` | 24 órás `HH:MM` vagy null. Alapból null. Nem időzónás, nem emlékeztető; idő csak dátummal adható meg. |
| Feladat | `sort_order` | Egész szám 0–2 147 483 647. Kihagyva a következő hely a testvérek között. A számítást és beszúrást ugyanaz a tranzakció védi. |

A projekt `description`, `color`, `is_archived` mezői szerepelnek a szerver szerkezetében, de a jelenlegi Dart Project modellben nem. A terv első szerződésébe ezért nem kerülnek “láthatatlanul írható” mezők. Bevezetésük külön, a desktopos megjelenítéssel együtt értékelhető. A feladat `completed_at` mezőjét a szerver tölti, csak olvasható UTC időpont vagy null: `done` állapotba lépéskor beállítja, ott megőrzi, más állapotnál törli, a meglévő desktopos szabállyal összhangban.

**Határidő:** `PATCH {"due_time":null}` a napot meghagyja. A dátum elvétele az időt is törli. A dátum megváltoztatása az időt megtartja, ha a kliens nem küld újat. Az API ezt a jelenlegi szerververzióból, atomikusan párosítja, mert a régi sync-kontraktus a dátumhoz idő nélkül érkező műveletet másképp kezeli. Kifejezett `due_date:null` és nem null `due_time` együtt `422`. Az API nem konvertál időzónára, és nem állít be éjfélt a dátum-only értékhez.

**Mozgatás:** projekten belüli szülőváltás `parent_id` PATCH-csel működik, ha a hierarchia érvényes. Új szülő esetén is megmarad a `sort_order`, ha a PATCH nem küld újat; azonos sorrendértéknél az ID dönt. Másik projektbe mozgatás és ennek konfliktusai későbbi külön műveletet igényelnek. Meglévő projekt törlése nem lehet a feladatok mozgatásának kerülőútja.

## 4. Listázás

- Mindkét listán `limit` alapértéke 25, tartománya 1–100. Válasz: `{"data":[...],"next_cursor":null}`; van további oldal, ha a `next_cursor` sztring. Nincs drága kötelező teljes darabszám. Stabil sorrend: `created_at DESC, id DESC`; a lista nem szerkesztői sorrend és nem adatbázis-pillanatkép. A képernyő saját rendezéséhez ott a `sort_order`.
- Projektek: `q` a névben történő részszöveges keresés. Feladatok: `project_id`, `parent_id` (UUID vagy `root`), `status`, `priority`, `due_from`, `due_to`, `q` a címben. A dátumhatárok inkluzívak, dátum nélküli feladat nem találat a dátumszűrőn. Fordított tartomány `422`. A szűrők együtt AND szerint működnek. `q` 1–100 karakter, trim után, kisbetű/nagybetű nélkül, szöveges rész-egyezés; a `%` és `_` nem minta. A `status` hiányában az archivált feladat nincs listában; külön `status=archived` lekérhető.
- A feladatlista **nem küldi le a megjegyzések szövegét**, a részlet viszont igen a `tasks:read` engedéllyel. Máshoz tartozó vagy nem engedélyezett projektre/parentre szűrt lista üres; részletkérés `404`.
- A kurzor átlátszatlan, aláírt, 24 óráig használható, rögzíti az utolsó rendezőkulcsot, az útvonalat, az identitást/jogosultsági kontextust és a szűrőket. A kliens az eredeti szűrőkkel kéri a következő oldalt. Manipulált, lejárt vagy eltérő kéréshez használt kurzor: `400 invalid_cursor`; jogosultságellenőrzés minden oldalon újra. Nem helyettesíti a változásfolyamot vagy a desktop sync cursort.

## 5. Hozzáférés és HTTP-szerződés

`Authorization: Bearer <token>` HTTPS felett. Fejlesztői helyi HTTP csak loopbacken, szintetikus fiókkal. Két kliensmód ugyanazon szerződés mögött:

1. **Felhasználói munkamenet:** a már meglévő Supabase Auth hitelesített JWT-je; ellenőrzött kibocsátó/aláírás/lejárat és megfelelő közönség, nem anonim fiók. A tulajdonos a hiteles identitásból származik.
2. **Automatizált vagy kézi integráció:** egy Nexora-token egy megnevezett klienshez. Csak létrehozáskor jelenik meg, szerveroldalon a nagy entrópiájú titok lenyomata tárolódik. Lejárathoz, visszavonáshoz és rotációhoz kötött. Gépi írási kulcsot nem teszünk frontend kódba, URL-be vagy diagnosztikai naplóba. Első körben a kulcskezelés a tulajdonosi, hitelesített kezelőfelület vagy egy helyi admin segéd; nem kell nyílt `/v1/tokens` felület. Az integráció azonosítója stabil marad a kulcs cseréjekor.

| Azonosító scope | Mit enged? |
|---|---|
| `projects:read` / `tasks:read` | Csak a megfelelő erőforrás olvasása. |
| `projects:write` / `tasks:write` | POST, PUT, PATCH a megfelelő erőforráson. Mivel az írás teljes objektumot ad vissza, a megfelelő olvasási scope is kell. |
| `projects:delete` / `tasks:delete` | Csak a logikai törlés, külön kiadandó. |

Projektlistára korlátozott token csak az engedélyezett projektekben működik; projektek létrehozásához explicit fiókszintű `projects:write` kell. A hiányzó/érvénytelen/visszavont token `401` Bearer challenge-dzsel, hiányzó scope `403`. Létezését is takarni kell annak, ami nem férhető hozzá: itemen `404`; hivatkozott nem látható szülőnél egységes, részletmentes hiba. A rangot, fiókot és tulajdonost sosem vesszük át a JSON-ból. Se Supabase admin-, se service-role kulcsot nem kap kliens. Olvasási és műveleti jogosultságot minden kérésnél, újrapróbálkozásnál is ellenőrzünk.

Kezdő korlátjavaslat: 64 KiB bejövő body, tulajdonosonként és kliensenként külön, próbával méretezett terheléskorlát. Első helyi default 120 olvasás és 30 írás/perc kliensenként, tulajdonosi összesített felső korláttal. `429` esetén `Retry-After`. Csak kérésazonosító, művelet, álnevesített kliens/fiók, erőforrás-azonosító, eredménykód és futásidő naplózandó; Bearer token, request body, megjegyzés és teljes hiba-stack nem. Az API-válaszok alapból `Cache-Control: no-store`; nincs megosztott gyorsítótár.

## 6. Párhuzamos írás és biztonságos újrapróbálkozás

### Verzióvédelem

`GET` részletnél erős, átlátszatlanként kezelendő `ETag` jön, például `"task-v1-7"`. A megjelenítési séma változásakor a tag reprezentációs része is változik, nem csak a rekordszám számít. Aláírási formátum nem kliensszerződés. PUT/PATCH/DELETE esetén pontos, erős tag kötelező `If-Match`-ben. Hiánya `428 precondition_required`, nem támogatott formátum (pl. wildcard) `400 invalid_precondition`, eltérő aktuális tag `412 stale_version`. Konfliktusnál a kliens új GET után dönt újrapróbálásról, nem küld automatikusan agresszív felülírást.

A verzióellenőrzés, hierarchiaellenőrzés és írás **ugyanabban a tranzakcióban**, a meglévő tulajdonosi szinkronlock alatt történik. Az API külső szerződése szigorú: elavult taggel még külön mezők esetén is megáll. A desktop saját mezőszintű konfliktuskezelése változatlan. Példa: az API a 7. verziót olvassa; a Windows-app elment egy megjegyzést a 8. verzióba; a régi taggel érkező API-státuszváltás `412`, és nem hoz létre desktopot blokkoló konfliktusrekordot. Az API-híváshoz nem készítünk külön desktop-eszközt és nem írjuk át az offline protokollt.

### POST ismétlés

Kötelező `Idempotency-Key` (1–128 látható ASCII karakter szóköz nélkül). A kulcs az autorizált tulajdonos, stabil integrációs azonosító (felhasználói kézi módnál felhasználó), metódus és útvonal kontextusában egyedi; egy felhasználói token frissítése nem változtatja meg a kulcs hatókörét. A szerver a validált, normalizált bemenet stabil lenyomatát tárolja, generált ID és időpont nélkül. Ugyanaz a kulcs + azonos kérés az eredeti `201` választ és azonos ID-t adja (jelölés: `Idempotency-Replayed: true`); eltérő tartalom `409 idempotency_conflict`. Visszavont hozzáférésnél a visszajátszás is tiltott; az időközben törölt eredeti erőforrásra `404` jön, és a régi kulccsal nem jön létre másolat. A foglalás, írás és replay-állapot egy tranzakció; nincs külön „már létezett az erőforrás, de nem ment el a kulcs” rés. Javasolt tesztküszöb 7 nap. Utána új kérésnek számít, ezért lejárat után a kliens ne próbálja újra vakon. Tartós külső üzleti hivatkozás külön későbbi funkció. 

## 7. Hibák és példák

A hibaválasz `application/problem+json`, az [RFC 9457](https://www.rfc-editor.org/rfc/rfc9457.html) alapján. Mezők: `type` (például `urn:nexora:problem:stale-version`), `title`, `status`, `detail`, stabil `code`, `request_id`; validációnál opcionális `errors: [{field,code,message}]`. A HEAD még hibánál sem tartalmaz body-t. A hibakódra építsen a kliens, ne a lefordítható üzenetre.

| HTTP | Jelentés és példakód |
|---|---|
| 400 / 415 | Értelmezhetetlen kérés, érvénytelen kurzor, hiányzó idempotenciakulcs vagy nem JSON írási tartalom. |
| 401 / 403 / 404 | Hozzáférési vagy nem látható/nem létező erőforrási hiba. |
| 405 | Az útvonal nem támogatja a metódust; `Allow` megadva. |
| 409 | Azonos kulcs más tartalommal, nem üres erőforrás törlése vagy más domainütközés. |
| 412 / 428 | Elavult vagy hiányzó írási verziófeltétel. |
| 413 / 422 | Túl nagy payload vagy érvénytelen mezők/szűrők. |
| 429 / 503 | Híváskorlát vagy átmeneti kiszolgálási hiba; adott esetben `Retry-After`. Záridőtúllépésnél nem találgatunk sikeres írást. |
| 500 | Nem várt belső hiba, request ID, részlet nélkül. |

Példa shellből. `NEXORA_API_BASE` a szerver alapcíme a `/v1` előtag nélkül, `NEXORA_TOKEN` egy teszt token környezeti változóban:

```bash
curl -sS -H "Authorization: Bearer ${NEXORA_TOKEN}" \
  "${NEXORA_API_BASE}/v1/tasks?status=open&priority=high&limit=20"

curl -i -X POST "${NEXORA_API_BASE}/v1/tasks" \
  -H "Authorization: Bearer ${NEXORA_TOKEN}" \
  -H "Content-Type: application/json" \
  -H "Idempotency-Key: demo-task-001" \
  --data '{"project_id":"8d273b21-cf69-4f3e-b976-e68618c3615c","title":"Próba feladat","due_date":"2027-01-15","due_time":"09:00"}'
```

`GET /v1/tasks/{task_id}` után, a válasz példában kapott ETag-jével:

```http
PATCH /v1/tasks/9804d517-1a97-402e-a531-ace689cff99b
Authorization: Bearer <teszt-token>
Content-Type: application/json
If-Match: "task-v1-7"

{"status":"done"}
```

Ugyanannak a feladatnak a teljes PUT body-ja például:
```json
{"parent_id":null,"title":"Próba feladat","notes":"","status":"done","priority":"none","due_date":"2027-01-15","due_time":"09:00","sort_order":0}
```

## 8. Megvalósítási felépítés és választás

**Ajánlott:** egy vékony HTTP-adapter, a Nexora saját szerződésével, egy meglévő PostgreSQL-adatforrás és közös műveleti mag. A Supabase Edge Function kézenfekvő hosztolási jelölt, külön állandó szerver nélkül. A szállítási réteg legyen cserélhető; a felhasználói API útvonalai és a modell ne függjenek a platform natív útvonalaitól. Éles vagy hosted konfigurációt ez a terv nem állít be.

| Lehetőség | Döntés |
|---|---|
| Nyers Supabase Data API vagy meglévő desktop sync RPC közvetlenül külső klienseknek | Nem ajánlott. Belső táblákat vagy desktop eszköz- és műveleti protokollt tenne külső szerződéssé, illetve nem adná a tervezett REST-jelentést. |
| Vékony HTTP-adapter és közös módosítási mag | Ajánlott. Ugyanaz a jogosultsági és konzisztencia-szabály a külső hozzáféréshez, külön URL-ekkel, hibákkal és dokumentációval. |
| Külön szolgáltatás cserélhető adapterrel, ugyanaz a DB | Tartalék, ha az Edge átjáró vagy a DB-identitás nem illeszthető szűk jogosultsággal. Külön üzemeltetés, de nincs kliensoldali API-változás. |

Útvonalválasztó → hitelesítés/jogosultság → validáció → projekt/feladat use case → szűk DB-lekérdezés vagy tranzakciós parancs → publikus válaszmodellek. A DB-határon az autorizált entitás és a fiók egyezése ellenőrzött; a runtime az erre szolgáló műveleteket kapja meg, nem szabad táblaírást. Az esetleges szűk, privilegizált belső művelet nem kap általános publikus EXECUTE-ot; a szabályt a tranzakció is újra ellenőrzi. Az HTTP-adapter **nem** hívja változtatás nélkül a meglévő `nexora_sync_push` wrapperét: az eszközregisztrációt vár, és a desktop fatörlést is kezeli. Közös magot vagy szűk új belépési pontot kell kialakítani a működő Desktop/RPC wrapper szerződésének megtartásával, közös per-owner lockkal, guard triggerek és `change_seq` megkerülése nélkül.

Az Edge útvonalfelelőse helyben igazolja mind a Supabase user JWT, mind a Nexora opaque token érkezését. Egy saját Bearer token nem Supabase JWT; az adapter nem tekintheti a platform elérhetőségét hitelesítésnek. A handlerben mindkettőt fail-closed módon ellenőrizzük. Ha a két mód nem fér össze az adott gateway konfiguráció mellett szűk jogosultsággal, marad ugyanaz a szerződés külön HTTP-adapterrel. Hivatkozás: [Supabase Edge Function auth fejlécek](https://supabase.com/docs/guides/functions/auth-headers).

## 9. Bővítés meglévő kliensek megtörése nélkül

| Jövőbeli bővítés | Bővítési pont | Határ |
|---|---|---|
| Tömeges Excel/CSV | `/v1/imports` külön előnézet/validáció és explicit jóváhagyás, illetve appon belüli import. | Ugyanazok a domainellenőrzések; a publikus API-n nem jelenik meg “néma Excel-upsert”. |
| Gépi batch | `POST /v1/task-batches`, `GET /v1/task-batches/{id}`; később opcionális aszinkron `202` és soronkénti eredmény. | Külön döntés az atomi/vegyes eredményre, mennyiségre és retry-ra; egyedi POST nem változik. |
| Tartós külső azonosító | Névtér + külső ID, tulajdonos/integráció szerint egyedi. | Nem helyettesíti a rövid távú POST idempotenciát; felülírás külön döntés. |
| Webhook / változásfolyam | Külön aláírt események stabil ID-val és tranzakciós outboxszal; választható szerveroldali feliratkozás. | Nincs ígéret pontosan egyszeri kézbesítésre. A lista-kurzorból nem lesz eseménycursor. |
| Megosztott workspace | Új workspace erőforrás, tagság/role és külön jogosultsági modell. | A jelenlegi erőforrásazonosítók maradjanak; addig nincs közös hozzáférés. |
| OAuth, SDK-k, AI-kliensek | Tulajdonosi delegálás, rövid életű hozzáférés; SDK-k az OpenAPI alapján. | Nem változik a projekt/feladat végpont és nem kerül hosszú életű kulcs a kliensbe. |
| Projektmezők, függőségek, egyedi mezők, fa-műveletek | Új opcionális válaszmező vagy önálló kapcsolat/command, ha üzleti szabály indokolja. | A v1 PUT kötelező mezőkészlete nem bővül utólag. Új V1 mező kezelése nem teheti destruktívvá régi PUT kliensek hívását. |

Verziózás: új opcionális válaszmező, új szűrő vagy útvonal mehet v1-be; régi kliensek ismeretlen válaszmezőket figyelmen kívül hagynak. A meglévő bemeneti mező, enum és PUT jelentésének törő változásához új főverzió vagy külön erőforrás kell. A jelenlegi v1 tervezet még fejlesztői egyeztetés alatt áll; kompatibilitási ígéretet csak tényleges fogyasztók és elfogadott szerződés után adunk.

## 10. Megvalósítási sorrend és elfogadás

| Lépés | Mit ad át? | Ellenőrzés |
|---|---|---|
| 0. Szerződés és helyi próba | OpenAPI, domain-egyezés, DB-jogosultsági és HTTP/JWT/token útvonalpróba eldobható lokális stacken. | Pontos projektmezők, kéttípusú token, per-owner izoláció, változatlan desktop sync-szerződés. |
| 1. Olvasás | Projekt- és feladat GET/HEAD/OPTIONS, szűrés, lapozás, ETag. | Egyszerű curl GET; másik fiók/eltérő scope; határértékek; HEAD body nulla; archivált és törölt adatok helyes kezelése. |
| 2. Írás | POST + idempotencia, PUT/PATCH + tranzakciós verzió. | Dupla POST és közben elvesző válasz, kulcsütközés, párhuzamos Windows/API módosítás, hibás mező miatti teljes visszautasítás, dátum/idő, fa és completed_at. |
| 3. Törlés | Külön scope, tombstone, szigorú levél/üres projekt ellenőrzés. | Élő gyermek és párhuzamos beszúrás esetén nincs részleges törlés, az utolsó projekt is védett; stale tag sikertelen, aktuális tag sikeres; desktop pull látja a törlést. |
| 4. Helyi végponttól végpontig | API-módosítás → meglévő pull → Windows kliens, és Windows mentés → API GET. | Mindkét irány, dirty szerkesztés megőrzése, régi szinkrontesztek zöldek, helyi és CI szintetikus adat. |
| 5. Hosted TEST, csak ha külön engedélyezett | Egy jóváhagyott TEST művelet a tulajdonosi határokon belül. | Külön engedély, scope-olt kulcs és tesztadat; éles telepítés nem része a tervnek. |

**Kiadási kapuk helyi/CI szinten:** validált OpenAPI és válaszpéldák; teljes módszer-/státusz- és authmátrix; konkurenciateszt ugyanazon adat mellett; érvénytelen és másik tulajdonoshoz tartozó hivatkozások ellenőrzése; titok- és bodymentes naplók; a meglévő desktop sync tesztjei továbbra is sikeresek. A DB-hez vezető kódot meglévő forráson, nem valós adaton kell ellenőrizni.

### Források és nyitott tervezési kapuk

- Nexora: [adatkontraktus](https://github.com/Imemoth/nexora/blob/b6de9cf/docs/architecture/data-contract.md), [aktuális státusz](https://github.com/Imemoth/nexora/blob/b6de9cf/docs/coordination/status-register.md), [határidő ADR](https://github.com/Imemoth/nexora/blob/b6de9cf/docs/architecture/decisions/0004-due-time-semantics-and-hosted-boundary.md), [környezeti szabály](https://github.com/Imemoth/nexora/blob/b6de9cf/docs/development-environment-policy.md). A korábbi sync dokumentumokban vannak régi, „még nem alkalmazva” státuszok; a dátumozott státusz- és elfogadási rekord az irányadó.
- [HTTP metódusok és feltételes kérések](https://www.rfc-editor.org/rfc/rfc9110.html), [428 és 429](https://www.rfc-editor.org/rfc/rfc6585.html), [OpenAPI 3.1.1](https://spec.openapis.org/oas/v3.1.1.html).
- A pontos host és DB-runtime szerep, a kulcskezelő helyi felülete, valamint a terheléskorlátok végleges értéke helyi próba alapján döntendő el. A terv nem feltételez új workspace-táblákat, nem ír át szinkronsémát és nem ígér éles szolgáltatást.


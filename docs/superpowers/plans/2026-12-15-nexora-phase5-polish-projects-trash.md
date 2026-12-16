# Nexora: Phase 5 javítások, Projects és Lomtár

> Csomagterv, nem megvalósítás. Bázis: PR #19, `feature/phase-5-ui-ux`, `b6de9cf5d1da11a0d40689888f4ff46fd7c70252`.
> Megvalósítás: külön, visszakövethető commitok; először regressziós teszt, utána a legkisebb javítás.

## PR-sorrend

- **#15 és #16:** korábbi V2 referenciaágak, ütköznek a mainnel; a #19 a kiválasztott funkciókat újra megvalósította. Bezárás merge nélkül, egymásra és #19-re hivatkozva; az ágak törlése nem része a csomagnak.
- **#19:** továbbra is Draft. A javítások után a pontos új HEAD-en friss CI és Windows-elfogadás kell. A Lomtár adatmodellje ne legyen előfeltétele a Phase 5 beolvasztásának.
- **REST API:** külön szál, `claude/nexora-rest-api-v1-3cfc45`, helyi `25fd95f`, nincs nyitott PR. A Lomtár API-kompatibilitását ebben a szálban külön egyeztetni. Nincs hosted migráció, merge vagy publikálás ebben a csomagtervben.

## 1. Phase 5 javítások

- [ ] Ctrl+F: Windows fizikai billentyűzeten feladatsor és Dashboard PASS, fókuszban lévő bal oldali sáv és státuszszűrő FAIL. Reprodukálni valódi fókuszpozícióval és a következő billentyű eseményével, nem pusztán közvetlen szövegbevitellel. Kiindulás: `lib/app/app_shell.dart`, `lib/app/sidebar_nav.dart`, `lib/features/tasks/presentation/keymap.dart`, `status_filter_bar.dart`, `task_search_field.dart`. Nem feltételezünk gyökérokot a reprodukció előtt.
- [ ] Mind a négy helyről ugyanaz a kereső kapja a fókuszt. Dashboardról térjen vissza a feladatlistába, és az első begépelt karakter külön kattintás nélkül jelenjen meg. A szűrőt és a mentetlen szerkesztést ne változtassa meg. Automatizált widgetteszt és fizikai Windows 4/4 szükséges.
- [ ] Bejelentkezőablak: `lib/app/account_panel.dart` Email és Password közé lokális térköz. Ne változzon a közös inputtéma vagy a belépési logika. Ellenőrzés: mindkét fókusz, Tab, jelszó takarása, Enter, inline hiba, Windows szövegméretezés.
- [ ] Ugyanazon új HEAD: releváns Flutter-tesztek, analyze, Windows CI és kézi retest. Korábbi célzott Windows-kör: X Save/Discard, tálcás kilépés és failed Save, emlékeztető és kétgépes szinkron fő esetei átmentek; ez nem teljes Phase 5 elfogadás.

## 2. Projects áttekintő és feladatsorok

- [ ] A Projects bal oldali jelölő kattintható gyűjtőnézet legyen, nem új adatbázis-entitás. A nyíl összecsukja a projektlistát, a + új projektet hoz létre; Home/Work/egyéb projekt továbbra is a saját feladatlistáját nyitja.
- [ ] A középső nézet meglévő projekteket mutat névvel és egységes összes/kész/lejárt számlálókkal. Meglévő projektazonosítók és deep-link viselkedés maradjanak meg; a navigáció a mentetlen szerkesztési kaput tartsa be. Ellenőrizni: kattintás, billentyűzet, üres és keskeny nézet, számláló jelentése.
- [ ] A feladatsorok cím, prioritás és határidő mezői széles nézetben igazodjanak; keskeny nézetben maradjon olvasható a cím és a határidő. **Státusz helye jobbra marad.** Az archivált elem az aktív listában alapból rejtett; külön archivált nézet/szűrő. A kész és az archivált ne mosódjon össze.
- [ ] A Projects fejléc jobb oldalán a Lomtár bejárata csak működő Lomtárral jelenjen meg. A navigációs szelet önmagában nem változtat törlési szerződést.

## 3. Visszaállítható Lomtár: külön szállítható adatkezelési szelet

- [ ] Feladatok/Projektek fülek, visszaállítás, külön megerősített végleges törlés. Első körben nincs automatikus ürítés. Archiválás külön állapot.
- [ ] Jóváhagyott szabály: **projekt és feladatai/alfeladatai együtt**. Megerősítés előtt érintett elemszám. Egy tranzakcióban rögzített pontos művelettagság; visszaállítás ugyanazokkal az azonosítókkal, szülőkapcsolatokkal és archiválási állapottal. Korábban külön lomtárazott vagy törölt elem nem jön vissza. Ha egy külön elem szülője lomtárban van, előbb a szülőt kell visszaállítani. Az utolsó aktív projekt és a mentetlen szerkesztés védelme maradjon.
- [ ] A jelenlegi `softDeleteProjectTree` / `softDeleteTaskTree` végleges szinkronjelölést küld, nem helyreállítható lomtárazást. A `20261116100000_nexora_due_time.sql` tiltja a meglévő törlésjelölés visszavonását. Ne csak gombfeliratot cseréljünk; külön visszaállítható állapot és végleges törlési átmenet kell. Régi törlésjelöléseket ne elevenítsünk fel. Fizikai adattörlésről nincs döntés.
- [ ] Elfogadás: helyi + kétgépes teszt. Külön lomtárazott gyerek nem áll vissza a projekttel; archivált gyerek archivált marad. Egy másik gépen közben hozzáadott vagy szerkesztett gyerek esetén látható konfliktus vagy új előnézet, nincs részleges művelet. Ismétlésnél nincs másolat, régi/offline kliens nem éleszti fel a végleg törölt elemet. REST DELETE és a restore szabályai előzetesen egyeztetve; hosted alkalmazás külön jóváhagyás.

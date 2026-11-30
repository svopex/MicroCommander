# MicroCommander

**MicroCommander je Salamander pro Mac / for macOS** – zdarma a open source
dvoupanelový správce souborů ovládaný jako Altap Salamander na Windows, přepis
[Open Salamanderu](https://github.com/OpenSalamander/salamander) (bez pluginů)
s jádrem v Rustu a tenkým UI ve Swift/AppKit. Web: <https://svopex.github.io/MicroCommander/>
(English: <https://svopex.github.io/MicroCommander/en/>). Licence GPL-2.0-or-later.
Altap Salamander je ochranná známka svého vlastníka; MicroCommander není s firmou
Altap spojen.

*A free, open-source Salamander for Mac: a dual-pane file manager for macOS that
works like Altap Salamander, a port of Open Salamander with a Rust core and a native
Swift/AppKit UI.*

Web běží na GitHub Pages z `index.html` v kořeni větve `main`. Sekce Kontakt má jako první
zvýrazněné tlačítko „Nahlásit chybu na GitHubu“ a za ním „Poslat e-mail“ – e-mailová adresa je v `data-email` obrácená a v base64 a `site/site.js`
ji složí až po kliknutí a otevře poštovního klienta (na stránce se nezobrazí,
roboti ji nenajdou); patička odkazuje na web autora <https://svopex.eu>.
Anglická verze webu je `en/index.html` (assety přes `../site/`); obě stránky mají
v navigaci přepínač CS / EN, v hlavičce `canonical` a `hreflang` (cs, en, x-default)
a obsah udržovaný 1:1; `site/site.js` volí texty podle `lang` stránky.
Motiv webu: přepínač v navigaci cyklicky volí podle systému / světlý / tmavý
(`site/theme.js` se načítá v `<head>` bez `defer`, aby se uložený motiv nastavil
před vykreslením; volba v `localStorage`). Barvy jsou v `site/style.css` jako
`light-dark()` a ruční volba přepne `color-scheme` atributem `data-theme`.
Při změně souborů v `site/` zvýšit v `index.html` i `en/index.html` číslo `?v=`
u odkazů na CSS a JS, jinak prohlížeče až 10 minut (cache GitHub Pages) drží starou verzi.

SEO webu (cílové dotazy „Salamander pro Mac“, „Altap Salamander alternativa“,
„Salamander for Mac“ apod.): title, description a H1 obou stránek míří na
„Salamander pro Mac / for Mac“, úvod vysvětluje vztah Altap Salamander → Open
Salamander → MicroCommander. Stránky mají sekci **Pro uživatele Salamanderu**
(`#salamander`: zkratky, panely, barvy, co zatím chybí, skutečný screenshot okna)
a **Časté otázky** (`#faq`, 7 rozbalovacích otázek v `<details>` – odpověď je
v HTML i zavřená, takže ji vyhledávače indexují). V `<head>` je JSON-LD `SoftwareApplication`
(+ `SoftwareSourceCode`, autor s odkazem na <https://svopex.eu>) a `FAQPage` – texty
FAQPage musí odpovídat viditelným odpovědím v `#faq`; dále Open Graph a Twitter Card
(`og:locale` cs_CZ / en_US s `og:locale:alternate`), odkaz na `llms.txt`, ověřovací
značky Google Search Console a Seznam Webmasteru (jen v `index.html`, `en/` patří
do stejné služby; Bing je ověřený importem z Google Search Console). Patička
obsahuje poznámku o ochranné známce Altap. Obrázky v obsahu mají `width`/`height`
a kromě ikon nahoře `loading="lazy"`.

- `site/og-image.png`, `site/og-image-en.png` – náhledy pro sdílení 1200×630
  (cs / en) a `site/screenshot-cs.webp`, `site/screenshot-en.webp` – screenshot do
  sekce Pro uživatele Salamanderu. Vznikly ze skutečného snímku okna
  (`SAL_SNAPSHOT=… SAL_LANG=cs|en`, panely spuštěné na ukázkových adresářích přes
  argumenty `-leftPanelPath … -rightPanelPath … -viewModeLeft 2 -viewModeRight 2`,
  okno 1060×760 pt přes `"-NSWindow Frame MicroCommanderMain" "200 150 1060 760 …"`),
  který `tools/compose_screenshot.py` (Pillow) ořízne od řádku s cestou (bez toolbaru
  a lišty disků), vyřízne pás prázdného místa pod seznamy a zmenší na 1760 px
  (2× šířka na webu); WebP přes `cwebp -q 85`.
- `sitemap.xml` – obě jazykové verze s `lastmod` a `xhtml:link` alternates; při
  změně obsahu stránek aktualizovat `lastmod`.
- `llms.txt` – stručný popis projektu pro jazykové modely (formát llmstxt.org).
- `632709df962ce1f96f4daba2fbbb760d.txt` – klíč IndexNow (Bing, Seznam, Yandex);
  obsah souboru je přesně klíč, nemazat ani neměnit.
- `robots.txt` projektové GitHub Pages nemají (vyhledávače ho čtou jen z kořene
  domény); odkaz na sitemapu je v `robots.txt` repozitáře
  [svopex.github.io](https://github.com/svopex/svopex.github.io), kde jsou
  i kódy Seznam Webmasteru pro ověření na kořeni domény.

## Prvotni zadani

Prepis aplikaci, zatim bez pluginu, do:
Jádro (souborové operace, virtuální souborové systémy, archivy, FTP/SFTP, hledání) napíšete jednou v Rustu.
Nad ním postavíte tenké UI: Swift/AppKit na Macu, WinUI nebo Win32 na Windows a GTK 4 (přes gtk4-rs) na Linuxu.
Zatim chci verzi pro MAC OS, tenke UI delej tedy pouze pro tuto platformu.
Puvodni zdrojove kody pro windows jsou v adresari `samandarin`.

> Adresář `samandarin/` (původní Windows zdrojáky Open Samandarin, ~138 MB) slouží
> jen jako lokální reference a do repozitáře se necommituje (viz `.gitignore`).
> Stáhne se skriptem `./fetch-samandarin.sh` (volitelně s názvem větve/tagu), který
> naklonuje https://github.com/KRtkovo-eu-AI/salamander včetně všech
> git submodulů (pluginy, 3rd-party), odstraní adresář `.git` a nahradí stávající
> obsah `samandarin/`.

## Stav realizace (2026-11-12)

Zadání je realizováno pro macOS: jádro `salcore` v Rustu + tenké UI ve Swift/AppKit
(dvoupanelový správce souborů). Původní Windows zdrojáky v `samandarin/` zůstávají
nezměněné a slouží jako reference chování (masky, VFS koncept).

### Architektura

```
┌─────────────────────────────┐
│  app/  Swift/AppKit UI      │  tenké UI: dva panely, příkazy, dialogy
│         (macOS, arm64)      │  volá jádro přes C ABI (core/include/microcommander.h)
├─────────────────────────────┤
│  core/  salcore (Rust)      │  jediné místo s veškerou logikou:
│         libsalcore.dylib    │  VFS trait + operace + hledání + FFI (C ABI)
└─────────────────────────────┘
```

- **Jádro** (Rust, crate `salcore`): virtuální souborové systémy za společným
  traitem `Vfs` – lokální disk, archivy ZIP/TAR/TAR.GZ (jen čtení), FTP (suppaftp;
  pool spojení – každý přenos a příkaz má vlastní řídicí spojení, takže panel
  lze vypisovat i během přenosu; výpis přes MLSD včetně skrytých souborů, na
  starších serverech LIST),
  SFTP (ssh2/libssh2; přihlášení heslem, souborem se soukromým klíčem
  OpenSSH/PEM – ed25519, ECDSA, RSA, i chráněným heslem – nebo klíči
  ze ssh-agenta). Souborové operace (copy/move/delete) pracují mezi libovolnou
  dvojicí VFS streamovaně po 256 KiB blocích, s hlášením průběhu a zrušením.
  Existující adresáře v cíli se slučují. Přesun na jednom lokálním svazku je
  přejmenování (okamžité), jinak se každá položka zkopíruje a její zdroj se
  smaže hned po potvrzeném zápisu; položky přeskočené kvůli existujícímu cíli
  zůstávají ve zdroji. Kopie či přesun do téhož adresáře a adresáře do sebe
  sama se odmítne, po chybě nebo zrušení nezůstane v cíli nedokončený soubor.
  Symbolické odkazy se přenášejí jako odkazy tam, kde to cíl umí (lokální
  disk, SFTP; i při rozbalení TAR), jinak se přenese to, na co ukazují.
  Odkaz na adresář na lokálním disku se v panelu chová jako adresář (řadí se
  mezi adresáře, má ikonu odkazu a Enter do něj vstoupí); kopie, přesun
  a mazání dál pracují s odkazem samotným, ne s jeho cílem, a do Obsazeného
  místa se cíl nepočítá.
  Hledání nad libovolným VFS s maskami ve stylu Salamandera (`*`, `?`, `#`,
  skupiny oddělené `;`, vyloučení za `|`; maska bez `*`, `?` a `.` hledá jména,
  která ji obsahují), volitelně bez podadresářů a s hledáním v obsahu souborů
  (text, HEX, rozlišení velikosti písmen, celá slova, regulární výraz – crate
  `regex`); nečitelné adresáře a soubory se přeskočí a spočítají. Volitelně
  i **hledání v archivech** na lokálním disku (`SAL_FIND_ARCHIVES`): soubor
  s příponou `.zip`, `.jar`, `.tar`, `.tgz` nebo `.tar.gz` se otevře jako VFS
  (formát se ověří podle obsahu) a projde stejnou maskou i hledáním v obsahu;
  nález nese cestu archivu a cestu uvnitř něj. Obsah se v archivu čte v pořadí
  dat (TAR.GZ se tak dekomprimuje jedním průchodem). Vytváření ZIP archivů (`pack_zip`,
  FFI `sal_pack_zip`) včetně adresářové struktury. **Zaheslované ZIP:** čtení
  AES-128/192/256 (WinZip AE-1/AE-2) i ZipCrypto; vytváření s AES-256
  (doporučeno) nebo ZipCrypto. Výpis šifrovaného
  archivu heslo nepotřebuje, heslo se nastavuje na otevřený archiv
  (`sal_vfs_set_password`) a chyby rozlišují „chybí heslo“ / „chybné heslo“.
- **FFI** (C ABI): `core/include/microcommander.h` + `core/include/module.modulemap`,
  implementace `core/crates/salcore/src/ffi.rs`. Handle = neprůhledný ukazatel,
  chyby jako kódy + text, panika jádra se zachycuje (nepřechází přes FFI).
- **UI** (Swift/AppKit) rozvržené podle originálu (help: `main.png`, `panel.png`):
  horní nástrojová lišta, lišta disků (kořen, domov, připojené svazky, FTP/SFTP servery),
  dva panely s prostřední svislou lištou operací (výchozí jen úzký pruh, ikony
  zapne Nastavení), řádek vestavěného terminálu (shell uživatele; ⌘F12 ho
  roztáhne na celé okno)
  a spodní lišta F-kláves (popisky se mění podle držených Shift/Ctrl/Alt/⌘ –
  ukazují jen to, co držený modifikátor s F-klávesou opravdu spustí).
  Oken může být víc (⌘N), každé má vlastní panely i terminál.
  Panel má řádek adresáře (aktivní panel zvýrazněný barvou, tlačítko disku,
  volné místo – u lokálního disku jako „195.6 GB (23.4 GB)“: místo k dispozici
  včetně uvolnitelného jako v macOS, tj. lokální snapshoty Time Machine a cache,
  a v závorce místo volné hned), sloupce Jméno/Přípona/Velikost/Datum/Čas/Atr, řádek „..“
  (UP-DIR), kurzor oddělený od označení (označené položky červeně) a informační
  řádek. Dialogy: progress se zrušením (tučný nadpis operace s položkami,
  např. „Mazání: 3 položek“, pod ním odkud a kam – Z: / Do: / V:, pak
  ukazatel a stav), správa FTP/SFTP serverů, okno hledání, interní
  prohlížeč (text/hex/obrázek).

### Struktura projektu

```
core/                       # Rust workspace
  Cargo.toml                # workspace (release: LTO, strip)
  crates/salcore/           # jádro (rlib + cdylib)
    src/lib.rs              # moduly jádra
    src/vfs.rs              # trait Vfs, VfsItem, cesty (join/split/normalize)
    src/local.rs            # lokální disk (std::fs + statfs)
    src/archive.rs          # společné pro archivy: index položek podle jména,
                            #   výpis adresáře z indexu, implikované adresáře
    src/zipfs.rs            # ZIP jako VFS (jen čtení, AES/ZipCrypto s heslem;
                            #   archiv a index položek načtené jednou při otevření)
    src/tarfs.rs            # TAR/TAR.GZ jako VFS – vlastní parser (ustar,
                            #   GNU longname, PAX, odkazy, kontrolní součty hlaviček;
                            #   tar.gz sdílená dekompresní session pro
                            #   jednoprůchodové rozbalení)
    src/ftp.rs              # FTP VFS (suppaftp, pool spojení, MLSD/LIST,
                            #   RETR/STOR streamy)
    src/sftp.rs             # SFTP VFS (ssh2, serializace přístupu zámkem)
    src/mask.rs             # masky ve stylu Salamandera (port myšlenky masks.cpp)
    src/ops.rs              # copy/move/delete mezi VFS, progress, cancel,
                            #   přesun přejmenováním, kontrola cíle
    src/find.rs             # rekurzivní hledání nad VFS (maska, podadresáře,
                            #   obsah souborů: text/HEX/celá slova/regex)
    src/pack.rs             # vytváření ZIP z položek libovolného VFS
                            #   (bez hesla / AES-256 / ZipCrypto)
    src/error.rs            # SalError + kódy pro FFI
    src/i18n.rs             # překlady hlášek jádra: tr/trf, tabulka EN
                            #   (český text → anglický), jazyk z FFI
    src/ffi.rs              # C ABI (handle, list, operace, find, pack, probe, masky)
  include/microcommander.h  # C hlavička pro UI (přes module.modulemap)
app/                        # tenké UI pro macOS
  Sources/Core.swift        # Swift obálka nad C ABI (Vfs, operace, progress)
  Sources/Localization.swift  # překlady UI: tr / trc / plural, jazyk
                            #   (Nastavení › Obecné, jinak jazyk macOS)
  Locales/en/*.json         # anglické slovníky UI (český text → překlad),
                            #   Makefile je kopíruje do Resources/Locales
  Sources/Panel.swift       # model panelu: lokace, řádky s „..“, kurzor,
                            #   označení, řazení, rychlé hledání, historie
  Sources/PanelView.swift   # vizuál panelu: řádek adresáře, tabulka, info řádek,
                            #   přetahování souborů ven i dovnitř
  Sources/FileGridView.swift  # režimy zobrazení; mřížka Stručný/Ikony/
                            #   Miniatury/Dlaždice
  Sources/Bars.swift        # nástrojová lišta, disky, prostřední lišta,
                            #   lišta F-kláves
  Sources/TerminalPane.swift  # vestavěný terminál (SwiftTerm): shell
                            #   v pseudoterminálu, řádek / celé okno,
                            #   adresář shellu ↔ aktivní panel, integrace zsh
  Sources/WindowController.swift  # hlavní okno, příkazy, směrování kláves
  Sources/Dialogs.swift     # progress, správa FTP/SFTP serverů,
                            #   interní prohlížeč, nabídka disků, dialog
                            #   operací (cíl kopie/přesunu, potvrzení mazání)
  Sources/Attributes.swift  # dialog Změnit atributy (⌘F2 / ⌃F2)
  Sources/Permissions.swift # dialog Oprávnění (⌃P): rwx, zvláštní bity,
                            #   skupina, rekurzivně jen soubory / adresáře
  Sources/DriveInfo.swift   # dialog Informace o jednotce (⌘F1 / ⌃F1)
  Sources/OccupiedSpace.swift  # dialog Obsazené místo (⌥F10 / ⌃Q)
  Sources/FindWindow.swift  # okno Vyhledat soubory a adresáře (⌃F/⌥F7)
                            #   a dialog Upřesnit možnosti
  Sources/Servers.swift     # uložené FTP/SFTP servery (UserDefaults),
                            #   hesla v Klíčence, připojení serveru v panelu
  Sources/Places.swift      # místa nabídky disků (pořadí, skrytí, vlastní
                            #   adresáře, zkratky ⌘0–⌘9) a dialog Upravit
                            #   nabídku disků
  Sources/Settings.swift    # Nastavení (⌘,): kategorie, volby v UserDefaults,
                            #   editor klávesových zkratek, Obnovit vše,
                            #   uložení nastavení do souboru a načtení z něj
  Sources/ColorScheme.swift # barevná schémata panelů (macOS + schémata
                            #   Salamandera), barvy položek a kurzoru
  Sources/KeyBindings.swift # klávesové zkratky příkazů (výchozí + uživatelské)
  Sources/SelfTest.swift    # self-test UI (SAL_SELFTEST=1)
  Sources/main.swift        # NSApplication, hlavní menu
  Info.plist
  AppIcon.icns              # ikona aplikace (generuje `make icon`)
tools/make-icon.swift       # vykreslí ikonu: oranžový disk s tlapkou mloka
                            #   ve stylu Salamandera na macOS dlaždici
tools/i18n_check.py         # kontrola úplnosti překladů (Swift, Rust, slovníky)
tools/compose_screenshot.py # složí screenshot okna pro web (site/screenshot-*.webp)
tests/main.swift            # end-to-end smoke test FFI (Swift CLI)
tests/sftp_test.sh          # SFTP end-to-end proti dočasnému sshd (make sftp-test)
Makefile                    # build celé aplikace jedním příkazem
index.html                  # webová stránka projektu (GitHub Pages z kořene
                            #   větve main, https://svopex.github.io/MicroCommander/)
en/index.html               # anglická verze webové stránky
site/                       # styly, skripty (tlačítka Kopírovat a Poslat e-mail,
                            #   přepínač motivu theme.js), ikona webové stránky,
                            #   náhledy og-image*.png a screenshoty screenshot-*.webp
sitemap.xml                 # mapa webu (cs + en) pro vyhledávače
llms.txt                    # popis projektu pro jazykové modely (llmstxt.org)
632709df962ce1f96f4daba2fbbb760d.txt  # klíč IndexNow
.nojekyll                   # GitHub Pages servíruje soubory bez Jekyllu
fetch-samandarin.sh         # stáhne původní zdrojáky do samandarin/ (bez .git)
fetch-swiftterm.sh          # stáhne SwiftTerm v připnuté verzi do vendor/
vendor/SwiftTerm/           # zdrojáky emulátoru terminálu (MIT; mimo repozitář,
                            #   stáhnou se při prvním `make`)
CODESIGNING.md              # vlastní certifikát pro podpis (trvalá oprávnění macOS)
samandarin/                 # původní Windows zdrojáky (reference, nemění se)
```

### Build a spuštění

Vyžaduje Rust (cargo v `~/.cargo/bin`) a Xcode Command Line Tools (swiftc).
Aplikace se sestavuje pro macOS 13 a novější (Makefile bere minimum
z `LSMinimumSystemVersion` v `app/Info.plist`).

Vestavěný terminál používá knihovnu [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm)
(licence MIT). První `make` si její zdrojáky stáhne z GitHubu do `vendor/SwiftTerm`
(verze připnutá tagem i commitem v Makefile, skript `fetch-swiftterm.sh`)
a přeloží je přes `swiftc` jako statickou knihovnu do `build/`; další sestavení
už síť nepotřebují. Licence knihovny se kopíruje do balíčku aplikace
(`Contents/Resources/SwiftTerm-LICENSE.txt`).

```
make            # sestaví jádro (release) i aplikaci: build/MicroCommander.app
make run        # sestaví a spustí aplikaci
make icon       # znovu vykreslí ikonu do app/AppIcon.icns (jen při změně návrhu)
make test       # unit testy jádra (cargo test)
make smoke      # end-to-end test FFI vrstvy (Swift CLI binárka)
make selftest   # self-test UI: klávesy, dialogy, F5/F8 (aplikace se sama ukončí)
make clean      # smaže build/
```

Nastavení (režimy zobrazení, pořadí disků, skryté soubory, poloha okna, adresáře
panelů – po dalším spuštění se otevřou stejné adresáře; z archivu či FTP nejbližší
lokální adresář) se ukládá
do předvoleb `com.github.svopex.microcommander`.

**Podpis:** `make` podepíše aplikaci certifikátem `MicroCommander Dev` z klíčenky
(pokud existuje), aby macOS po každém buildu znovu nežádal o přístup ke složkám
(Stahování apod.). Vytvoření certifikátu popisuje [CODESIGNING.md](CODESIGNING.md);
bez něj zůstane ad-hoc podpis.

Aplikace se spouští jako `build/MicroCommander.app`; knihovna `libsalcore.dylib`
je součástí bundle (`Contents/Frameworks`, načítá se přes `@rpath`).

### Jazyk rozhraní

Aplikace je česky a anglicky. Jazyk se volí v Nastavení › Obecné (Podle systému /
Čeština / English) a projeví se po restartu; „Podle systému“ = čeština, když je
preferovaným jazykem macOS, jinak angličtina. Přeložené je celé UI (menu, dialogy,
nápověda F1, názvy příkazů klávesových zkratek) i chybové hlášky jádra (Swift předá
jazyk jádru přes `sal_set_language`). Stejný jazyk má i AppKit a systémové
dialogy (standardní položky menu, dialogy otevření a uložení): `Info.plist` uvádí `CFBundleLocalizations` cs/en a
`Localization.applyToProcess()` nastaví při startu pro běh aplikace
`AppleLanguages` na zvolený jazyk. Self-test a kontrola kláves běží vždy česky;
proměnná prostředí `SAL_LANG=cs|en` volbu přebije (např. pro `SAL_SNAPSHOT`).

Pro vývojáře: zdrojové texty jsou česky a slouží jako klíče slovníků. Ve Swiftu
`tr("text")`, s hodnotami `tr("Smazat %@?", name)` (hodnoty jako String přes `%@`,
ne interpolace), tvary podle počtu `plural(n, "soubor", "soubory", "souborů")`
a stejný text s různým významem `trc("undo", "Zpět")` (klíč `undo|Zpět`); překlady
v `app/Locales/en/*.json`. V jádře `tr("…")` / `trf("… {} …", &[&x])` a tabulka `EN`
v `core/crates/salcore/src/i18n.rs`. Úplnost kontroluje `python3 tools/i18n_check.py`
(české texty mimo tr, chybějící překlady, počet zástupných symbolů, konflikty mezi
slovníky); texty bez diakritiky kontrola nepozná, nové texty proto vždy psát přes `tr`.

### Ovládání

Ovládání odpovídá Salamanderu; Ctrl zkratky mají na Macu i variantu s ⌘.
Na klávesnici Macu F-klávesy vyžadují Fn (nebo zapnout „Používat F1, F2 atd.
jako standardní funkční klávesy“). Přehled zobrazí F1.

- **Panely:** ↑↓ PgUp PgDn Home End – pohyb kurzoru; Enter / dvojklik – otevřít
  adresář, archiv (ZIP/TAR/TAR.GZ jako panel; pozná se podle obsahu, samostatný
  `.gz` bez TAR uvnitř archiv není) nebo soubor ve výchozí aplikaci;
  **spustitelný shell skript** (právo `+x` a shebang `sh`/`bash`/`zsh`/`dash`/`ksh`,
  i přes `/usr/bin/env`; přípona nerozhoduje) Enter spustí ve vestavěném
  terminálu v adresáři panelu (terminál se roztáhne na celé okno, aby byl
  vidět výstup) – skript bez `+x` nebo bez shebangu se jen otevře;
  **⌘Enter** – spustit / otevřít systémově bez vstupu dovnitř (aplikace `.app`
  se spustí, archiv se otevře ve výchozí aplikaci, adresář ve Finderu, skript
  se shebangem se otevře podle přípony – bez přípony v textovém editoru;
  z archivu či FTP se soubor nejdřív rozbalí do dočasného adresáře);
  ⌫ / „..“ – nadřazený adresář (kurzor se vrátí na adresář, ze kterého se
  přišlo; na kořeni archivu/FTP se lokace zavře); Tab – druhý panel;
  Home / End (fn+← / fn+→, ⌘← / ⌘→) a ⌥↑ / ⌥↓ – první položka (obvykle „..“) /
  poslední položka ve všech režimech zobrazení (i když systém nebo klávesnice
  posílá Home/End jako příkaz začátek/konec dokumentu); PgUp/PgDn listují
  panelem i z řádku terminálu;
  ⌥← / ⌥→ – historie; ⌘\ – kořen; ⌘. (⌃.) – poslat aktuální adresář do druhého panelu (přepne se druhý panel);
  ⌘⇧. (⌃⇧.) – převzít adresář z druhého panelu (přepne se aktivní; oba směry fungují
  i v archivu a na FTP/SFTP – panel převezme i zanoření, „..“ vede ven); ⇧F7 / ⌘G / dvojklik na řádek adresáře – zadat cestu
  (v archivu a na serveru cestu uvnitř něj); historie ⌥← / ⌥→ si pamatuje i zanoření do archivu
  či serveru, po jeho zavření (F12, „..“ na kořeni) se kroky do něj zahodí a spojení se uzavře;
  pravé tlačítko na řádku adresáře – Změnit adresář… / Kopírovat cestu do schránky;
  ⌥⌘C (Úpravy › Kopírovat cestu adresáře, ⌃⌥Insert) – cesta aktuálního adresáře
  aktivního panelu do schránky (u archivu/FTP tak, jak ji ukazuje řádek adresáře)
- **Označování:** Space / Insert – označit a posunout; ⇧↑↓, ⇧PgUp/PgDn,
  ⇧Home/End, ⌘klik, ⇧klik; ⌘A – označit vše (opakovaný stisk označení zruší;
  adresáře podle Nastavení, výchozí i adresáře), ⌃D – nic; Num + / Num − (⌘= / ⌘−) –
  podle masky (stejné masky jako při hledání: `*`, `?`, `#`, skupiny `;`,
  vyloučení za `|`); Num * – invertovat (adresáře podle Nastavení). Operace pracují s označenými položkami,
  bez označení s položkou pod kurzorem.
- **Režimy zobrazení** (⌥1–⌥6, menu Zobrazení, tlačítko na liště, kontextové
  menu): Stručný (sloupce jmen, každý široký podle nejdelšího jména v něm,
  bez zkracování, nejvýš na šířku panelu; ←/→ přeskakují sloupec), Podrobný (výchozí),
  Ikony, Miniatury (náhledy Quick Look u lokálních souborů), Dlaždice (ikona +
  typ, velikost, datum), Typy (Podrobný se sloupcem Typ). Režim se pamatuje
  zvlášť pro levou a pravou stranu.
- **Skryté soubory:** ⌃H (jako Ctrl+H v Salamanderu) / tlačítko s okem / Zobrazení › Zobrazovat
  skryté soubory – přepíná oba panely a volba se pamatuje. Za skryté se
  považují jména s úvodní tečkou i položky s příznakem UF_HIDDEN (jako Finder,
  např. `~/Library`); informační řádek ukazuje počet skrytých.
- **Rychlé hledání:** psaní písmen skáče na položku podle prefixu, ↑↓ další
  shoda, Escape konec.
- **F-klávesy:** F1 nápověda, F2 přejmenovat (přímo v panelu bez dialogu:
  předvybrané jméno bez přípony, Enter potvrdí, Escape zruší, klik jinam
  potvrdí; jméno jiné existující položky se odmítne), F3 prohlížeč, F4 editor, F5
  kopírovat, F6 přesunout (oba s dialogem cíle; u jediné položky cíl, který
  není existujícím adresářem, znamená nové jméno v existujícím adresáři – jako
  v Salamanderu; cíl s koncovým „/“ nebo cíl pro více položek se nabídne
  vytvořit jako adresář), F7 nový adresář, F8 / Delete
  (i ⌘⌫) smazat do koše, ⇧F8 / ⌘F8 / ⇧Delete smazat trvale bez koše (v archivu,
  na FTP/SFTP a na discích bez koše – např. pCloud Drive nebo svazek Time
  Machine – koš není, maže se vždy trvale a potvrzení to uvede; v okně Hledat
  se u výběru z více disků přesune do koše, co jde, a trvale se smaže jen to,
  co leží na disku bez koše; dotazy na cíl,
  potvrzení mazání i konflikt existujících cílů jsou dialogy ve stylu
  Salamandera, stejné jako Informace o jednotce: text, vstupní pole, dole
  tlačítka; Enter potvrdí, Escape zruší),
  F9 aplikace Terminal v adresáři panelu (samostatné okno vedle vestavěného
  terminálu), F10 ukončit, F11 FTP/SFTP servery, F12 odpojit /
  zavřít archiv, **⌘F12 vestavěný terminál na celé okno a zpět**; **⇧F3 Zobrazit ve Finderu** (jako Shift+F3 Salamandera, který otevírá aktivní složku v Exploreru; i v menu Soubory: označené položky, jinak položka pod kurzorem se vyberou ve Finderu, na „..“ se otevře adresář panelu, v archivu se ukáže soubor archivu, na FTP/SFTP nedostupné); ⇧F4 nový soubor, ⇧F6 přejmenovat; ⌘F1 / ⌃F1 informace o
  jednotce; **⌘F2 / ⌃F2 změnit atributy**
  (dialog podle Salamandera: Jen pro čtení a Skrytý třístavově – smíšený stav
  = neměnit, změna data a času Změněno / Vytvořeno / Otevřeno, Nastavit
  aktuální, Včetně podadresářů; označené položky, jinak položka pod kurzorem;
  jen lokální disk; Windows atributy jsou vidět, ale nedostupné); ⌃F3–⌃F6 řazení podle
  jména/přípony/času/velikosti (opakovaně obrací), ⌃F9 obnovit, ⌃F10 porovnat
  adresáře (označí odlišné soubory; shodu ohlásí); ⌥F1/⌥F2 disk vlevo/vpravo, ⌥F5 zabalit do
  ZIP, ⌥F6 rozbalit do druhého panelu, ⌥F7 hledat (také ⌃F), ⌥F10 obsazené místo
  (také ⌃Q; dialog ve stylu Informací o jednotce: umístění, položka nebo počet
  označených položek, velikost v bajtech i zaokrouhleně, počty souborů
  a adresářů; hodnoty lze označit a zkopírovat, zavírá se Enterem nebo Escape;
  u označených adresářů se během výpočtu postupně místo „DIR“ ve sloupci
  Velikost zobrazí jejich spočítaná velikost, která zůstává do změny adresáře;
  nepřístupné adresáře se přeskočí a výpočet pokračuje). Sloupec Velikost
  se rozšíří, aby se vešlo celé nejdelší číslo (velké soubory i spočítané
  adresáře), v jiném adresáři se vrátí na výchozí šířku.
- **Duplikovat** (⌘D jako ve Finderu; Soubory › Duplikovat, kontextové menu):
  označené položky (jinak položka pod kurzorem) se zkopírují do téhož adresáře
  jako „jméno kopie.přípona“, další jako „jméno kopie 2.přípona“ (adresáře
  i s obsahem); kurzor se postaví na první kopii. Jen lokální disk.
- **Oprávnění** (jako Ctrl+P v Salamanderu): ⌃P (Soubory › Oprávnění…,
  kontextové menu) otevře vlastní dialog – okno Informace z Finderu neumí
  nastavit spouštění. Zaškrtávací mřížka Čtení / Zápis / Spouštění pro
  vlastníka, skupinu a ostatní, zvláštní bity Set UID / Set GID / Sticky,
  pole **Číselně** (např. `755`; psaní platného čísla hned přepíše zaškrtnutí,
  3 číslice = bez zvláštních bitů) se symbolickým náhledem `rwxr-xr-x`.
  Vlastník je jen ke čtení (změna vyžaduje root), **skupinu** lze změnit na
  jinou skupinu uživatele. U více položek je bit, který se liší, ve smíšeném
  stavu (pomlčka) a nemění se – každá položka si ho ponechá. **Včetně
  podadresářů** změní i obsah adresářů; **Použít na** pak omezí změnu na
  soubory i adresáře / jen soubory / jen adresáře (platí i pro vybrané
  položky – např. 644 jen souborům a 755 jen adresářům). Symbolické odkazy se
  přeskakují; chyby jednotlivých položek se nahlásí najednou. Jen lokální disk.
- **Vlastnosti** (jako Alt+Enter v Salamanderu): ⌥↩ / ⌘I
  (Soubory › Vlastnosti…, kontextové menu) otevře
  okno Informace z Finderu pro označené položky (jinak pro položku pod
  kurzorem) – Otevřít v aplikaci, Sdílení a oprávnění atd. Otevírá se systémovou
  službou Finderu „Zobrazit informace“ (bez AppleScriptu a dotazu na povolení);
  je-li služba vypnutá, položky se vyberou ve Finderu (pak ⌘I). Víc než 20 oken
  se otevře až po potvrzení. Jen lokální disk.
- **Informace o jednotce** (jako Ctrl+F1 v Salamanderu): ⌘F1 / ⌃F1 (Panel ›
  Informace o jednotce…) ukáže údaje o svazku, na kterém leží adresář aktivního
  panelu (u archivu svazek se souborem archivu): název svazku, přípojný bod,
  zařízení (u síťové jednotky adresa sdílení), UUID svazku, typ (interní /
  externí / výměnný disk, síťová jednotka), využité a volné místo a kapacitu
  v bajtech i zaokrouhleně s koláčovým grafem, velikost a počty bloků, systém
  souborů a jeho příznaky (velká a malá písmena, šifrování, žurnál, zhuštěné
  soubory, odkazy, ACL…). Hodnoty lze označit a zkopírovat; dialog je jen pro
  čtení, zavírá se Enterem nebo Escape. Jen lokální disk (ne FTP/SFTP).
- **Nabídka disků** (⌥F1 levý / ⌥F2 pravý panel, tlačítko disku na řádku
  adresáře): kořen, domov, připojené svazky, **vlastní adresáře** a **uložené
  FTP/SFTP servery** (výběr serveru ho připojí v daném panelu), na konci
  „FTP/SFTP servery…“ (správa) a „Upravit nabídku disků…“; kurzor začíná na
  místě, kde panel je. ↑/↓ cyklí (z poslední položky na první a obráceně),
  Home/End, číslice 1–9 (horní řada i numerická klávesnice) položku rovnou
  vyberou a otevřou, Enter potvrdí, Escape nebo klik mimo
  zavře. Najetí myší označí řádek pod kurzorem. **Pořadí** je jedno společné pro všechny položky (disky, adresáře
  i servery lze libovolně promíchat); výchozí Domů, „/“, svazky, adresáře,
  servery. Mění se šipkami nahoru/dolů vpravo v řádku, klávesami ⌥↑ / ⌥↓
  (⌘↑ / ⌘↓), v dialogu Upravit nabídku disků nebo pravým tlačítkem na liště
  disků (Na první místo / Posunout doleva / doprava / Skrýt). Pořadí se
  pamatuje a platí pro lištu i nabídku; nová místa (svazek, adresář, server)
  se řadí na konec. Nabídka je široká podle nejdelší položky, text je vždy na
  jednom řádku.
- **Upravit nabídku disků** (menu Panel, poslední položka nabídky disků,
  pravé tlačítko na liště disků): všechna místa v pořadí nabídky; zaškrtnutí
  „Zobrazit“ = položka je v nabídce a na liště disků, odškrtnutá je **skrytá**
  (i disk nebo server). **Přidat adresář…** přidá vlastní adresáře (i více
  najednou), **Odebrat** je smaže, dvojklik na název vlastního adresáře ho
  přejmenuje; pořadí se mění **přetažením myší** nebo šipkami pro vybranou
  položku. Sloupec **Zkratka** přiřadí místu ⌘0–⌘9 (stisk v hlavním okně
  otevře místo v aktivním panelu, i skryté; s fokusem v terminálu má přednost
  příkaz se stejnou zkratkou – výchozí ⌘1–⌘9 přepínají záložky terminálu; stejná zkratka se jinému místu
  odebere; zkratka je vidět i v nabídce disků). Změny platí hned. Lišta disků
  ukazuje disky a vlastní adresáře (servery jen v nabídce). Uložení
  v předvolbách: `placesOrder` (pořadí), `hiddenPlaces` (skryté),
  `customFolders` (adresáře), `placeShortcuts` (zkratky).
- **Nastavení** (⌘, v aplikačním menu) ve stylu dialogu Konfigurace
  Salamandera: vlevo kategorie, vpravo stránka s nadpisem, změny se uloží až
  tlačítkem **OK** (Zrušit je zahodí).
  - **Obecné:** Před ukončením uložit adresáře panelů (výchozí zapnuto,
    předvolba `savePanelPaths`; vypnuté = po spuštění domov a „/“).
  - **Panely:** Zobrazovat skryté soubory a adresáře (jako ⌃H, výchozí vypnuto,
    předvolba `showHiddenFiles`); Označit vše (⌘A)
    a Invertovat označení i s adresáři – výchozí zapnuto (vypnuté = ⌘A označí
    a Num * invertuje jen soubory), zrušení označení platí vždy i pro adresáře
    (předvolba `selectAllIncludesDirs`).
  - **Barvy:** barevné schéma panelů podle Konfigurace › Barvy Salamandera
    (předvolba `colorScheme`): **macOS – podle systému** (výchozí; systémové
    barvy, světlý/tmavý režim podle macOS), **macOS – tmavé** (systémové barvy
    a vynucený tmavý režim celé aplikace) a schémata převzatá z Open Salamanderu se světlým okolím panelů –
    **Open Salamander** (bílé pozadí, označené červeně, šedý kurzor), **Windows
    Explorer** (označené bíle na tmavě modré), **Norton Commander** (azurová
    na tmavě modré, označené žlutě, tyrkysový kurzor) a **DOS Navigator** (bílá
    na tmavě šedé). Schéma barví položky, kurzor, označení a řádek adresáře
    v tabulce i mřížce.
  - **Hlavní okno:** Zobrazovat lištu příkazů mezi panely – výchozí vypnuto,
    mezi panely je jen úzký dělicí pruh jako v Salamanderu (`showMiddleBar`).
  - **Klávesnice:** klávesové zkratky všech příkazů (tabulka Příkaz / Klávesové
    zkratky s hledáním). Přidat zkratku… (nebo dvojklik) zaznamená stisk klávesy –
    zkratka používaná jiným příkazem se po potvrzení přeřadí, písmeno bez
    modifikátoru se odmítne (blokovalo by rychlé hledání); Odebrat zkratku…,
    Výchozí (vybraný příkaz) a Obnovit zkratky (všechny příkazy). Podle zkratek se řídí obsluha kláves,
    zkratky v menu i popisky lišty F-kláves. V textových polích (úprava
    cesty) se nepoužijí zkratky potřebné pro psaní (⌘A/⌘C/⌘V/⌘X/⌘Z,
    ⌃písmeno, šipky); terminál si nechává ještě víc kláves (viz Vestavěný
    terminál). V tabulce jsou i pohyb a označování v panelu (Otevřít položku
    ⌘↓ / ⌘PgDn, Spustit systémově ⌘↩, První / Poslední položka ⌥↑ / ⌥↓ a ⌘← / ⌘→,
    Označit položku Insert, historie ⌥← / ⌥→, nadřazený adresář ⌘PgUp, kořen ⌃⌫,
    mazání Delete / ⌘⌫ / ⇧Delete) a ovládání terminálu (⌘Tab / ⌃Tab panel ↔
    terminál, ⌃↩ cesta položky, ⌃[ / ⌃] cesty panelů, ⌘1–⌘9 záložky). Pevné
    zůstávají jen šipky, PgUp/PgDn, Home/End, Enter, Tab, Esc, ⌫ a mezerník
    (bez modifikátoru nebo s ⇧) a psaní pro rychlé hledání. ⌘0–⌘9 lze přiřadit
    také; v panelu má přednost místo z nabídky disků se stejnou zkratkou,
    v terminálu příkaz. Uloží se jen změny oproti výchozím (předvolba `keyBindings`).
  - **Obnovit vše** (vlevo dole): nastaví všechny volby na všech stránkách
    i klávesové zkratky na výchozí hodnoty.
  - **Uložit do souboru… / Načíst ze souboru…** (vlevo dole): nastavení z dialogu
    (všechny stránky včetně klávesových zkratek) se uloží do souboru JSON
    (výchozí název `MicroCommander-nastaveni.json`) a dá se z něj znovu načíst,
    např. na jiném počítači. Soubor má značku formátu a verzi; klíče odpovídají
    předvolbám (`savePanelPaths`, `showHiddenFiles`, `selectAllIncludesDirs`,
    `showMiddleBar`, `colorScheme`, `keyBindings`). Chybějící volba dostane
    výchozí hodnotu, cizí JSON a soubor z novější verze se odmítnou, zkratky
    neznámých příkazů a nepřiřaditelné klávesy se přeskočí. Ukládá se, co
    dialog právě ukazuje (i rozpracované změny). Obnovit vše i Načíst ze
    souboru… jen naplní dialog – platit začnou až tlačítkem **OK**, Zrušit
    ponechá dosavadní nastavení. Mimo soubor zůstávají nabídka disků, uložené
    servery, režimy zobrazení, poloha okna a historie hledání.
- **FTP/SFTP servery** (F11, tlačítko FTP/SFTP v liště disků, poslední položka
  nabídky disků): seznam libovolného počtu uložených serverů – **+** přidá,
  **−** odebere (po potvrzení), **Duplikovat** vytvoří kopii vybraného serveru
  se všemi nastaveními (i uloženým heslem) s názvem „… (kopie)“, vybraný server se upravuje ve formuláři vpravo
  (název, protokol, server, port, uživatel, ověření). Úpravy se ukládají
  průběžně (přepnutí serveru, Připojit, Zavřít/Escape); Enter nebo dvojklik
  připojí vybraný server v panelu, odkud byl dialog otevřen. Každý panel může
  být připojený k jinému serveru zároveň; F12 spojení zavře. U SFTP volba
  ověření – Heslo / **Soubor s klíčem** / Klíče ze ssh-agenta. Soubor s klíčem
  se předvyplní prvním z `~/.ssh/id_ed25519`, `id_ecdsa`, `id_rsa`; tlačítko
  Vybrat… otevře `~/.ssh` (i skryté soubory). Klíč chráněný heslem aplikace
  pozná sama a vyzve k zadání hesla ke klíči; chyby rozlišují chybné heslo ke
  klíči, klíč odmítnutý serverem a chybějící soubor. Heslo (heslo ke klíči) se
  ukládá jen se zaškrtnutým „Uložit heslo do Klíčenky“ – do macOS Klíčenky
  (služba „MicroCommander FTP/SFTP“), jinak se při připojení z nabídky disků
  vyžádá. Seznam serverů je v předvolbách (`servers`, JSON bez hesel).
  Neúspěšné připojení nabídne „Upravit server…“, Zrušit v průběhu připojování
  dialog hned zavře.
- **Vyhledat soubory a adresáře** (⌃F, ⌘F, ⌥F7 – podle dialogu Find
  Salamandera): nemodální okno, lze jich otevřít víc a během hledání pracovat
  v panelech. **Název** (masky, poprvé `*.*`; maska bez `*`, `?` a `.` hledá
  jména obsahující text – `dog` najde `hotdog.jpg`, `dog.` jen `dog`), **Hledat
  v** (předvyplněno adresářem panelu, víc adresářů oddělených `;`, **Přidat** ›
  Procházet… / Všechny místní jednotky), **Včetně podadresářů**, **Hledat
  v souboru** – rozbalí část **Obsahující** s volbami Šestnáctkový režim
  (`01 02 "text" 00`), Rozlišovat malá a velká písmena, Celá slova a Regulární
  výraz (vyhodnocuje se po řádcích, konec řádku je LF i CRLF; tlačítko › vkládá konstrukce),
  **Upřesnit…** (atributy R/H/E/adresář třístavově, velikost nejméně/nejvýše,
  změněno během / od–do). Pole mají historii. **Najít** (Enter, ⌃F) se během
  hledání mění na **Zastavit** (Escape, ⌥P); šipka vedle nabízí Vytřídit –
  Průnik (⌃I), Vytřídit – Odečíst (⌃S) a Připojit k nalezeným položkám (⌃W).
  Titulek ukazuje hledanou masku, stavový řádek prohledávaný adresář, po
  skončení označení (velikost, počty), „Zastaveno.“, „Nenalezeny žádné soubory
  nebo adresáře.“ a počet přeskočených nečitelných položek. Seznam **Nalezené
  položky: (N)** se sloupci Název, Cesta, Velikost, Datum, Čas, Atributy (klik
  na záhlaví řadí, znovu obrací; adresáře nahoře, pokud není Možnosti › Řadit
  soubory a adresáře dohromady). V seznamu: Enter otevřít (adresář v panelu),
  ⇧Enter otevřít všechny označené, mezerník Ukázat (panel přejde na položku),
  F3 zobrazit, F4 upravit, F8 / Delete odstranit do koše, ⇧F8 / ⇧Delete
  trvale, ⌃H skrýt, ⌃⇧H skrýt duplicity,
  ⌘C / ⌃C kopírovat soubory do schránky (pro panel i Finder), ⌘X vyjmout
  (⌘V v panelu je pak přesune), ⌥⌘C / ⌥⌘⇧C /
  ⌃⌘C cestu + název / název / cestu jako text (i ⌥Insert varianty), ⌘A vybrat vše.
  Dokud je okno aktivní, hlavní menu nahradí menu dialogu (Soubory, Příkazy,
  Upravit, Zobrazit, Možnosti). V archivu či na FTP/SFTP se hledá ve VFS panelu.
  **Hledat v archivech** (jen při hledání na lokálním disku, předvolba
  `findArchives`): prohledá i obsah archivů ZIP, TAR a TAR.GZ – soubory
  s příponou `.zip`, `.jar`, `.tar`, `.tgz`, `.tar.gz` – jménem i volbou Hledat
  v souboru. Archiv se chová jako adresář: sloupec Cesta ukazuje cestu archivu
  a cestu uvnitř, podadresáře archivu se řídí volbou Včetně podadresářů.
  Položku z archivu lze Ukázat (panel vstoupí do archivu, „..“ vede zpět
  k jeho souboru), Otevřít a Zobrazit (rozbalí se do dočasného adresáře, na
  heslo se zeptá až zde); Zobrazit ve Finderu ukáže soubor archivu. Upravit,
  Odstranit a kopírování souborů do schránky pro ni nejsou (archivy jsou jen
  pro čtení). Při hledání v obsahu se zaheslované soubory přeskočí a započítají
  mezi nečitelné položky stejně jako poškozený archiv; archiv uvnitř archivu
  se neotevírá. Velké archivy hledání zpomalí – každý se musí otevřít a u TAR.GZ
  celý dekomprimovat.
  Nastavení a historie: předvolby `find*` (`findNamedHistory`,
  `findLookInHistory`, `findContainingHistory`, `findAdvanced`, …).
- **Schránka souborů** (⌘C / ⌘X / ⌘V, i ⌃C / ⌃X / ⌃V; menu Úpravy, kontextové
  menu panelu; zkratky jdou změnit v Nastavení › Klávesnice): ⌘C zkopíruje
  označené položky (jinak položku pod kurzorem) do systémové schránky jako
  soubory – vložit je lze v druhém panelu, v jiném okně i ve Finderu a naopak
  soubory zkopírované ve Finderu jdou vložit do panelu. ⌘V vloží soubory ze
  schránky do adresáře aktivního panelu (i na FTP/SFTP server; při konfliktu se
  zeptá přepsat / přeskočit); po ⌘X (Vyjmout) je vložení přesune. Vložení do
  adresáře, kde položka už leží, vytvoří duplikát „jméno kopie.přípona“
  („kopie 2“, …). Do schránky jdou jen položky z lokálního disku (ne z archivu
  či FTP/SFTP). V textových polích a v terminálu tytéž klávesy dál pracují
  s textem.
- **Přetažení myší ven z aplikace:** položku (nebo všechny označené, pokud se
  táhne za označenou) lze přetáhnout do Finderu, Zpráv (iMessage), Mailu
  a dalších aplikací ve všech režimech zobrazení; tažení začne po posunu myši
  o pár bodů. Platí zvyklosti macOS a rozhoduje cíl: Finder na stejném disku
  soubory přesune a se stisknutým ⌥ (Option) zkopíruje, na jiný disk je
  zkopíruje a s ⌘ přesune, s ⌃ vytvoří odkaz; puštěním na Koš v Docku se
  přesunou do koše. Tažení se stisknutým ⌘ označení položek nemění. Aby se
  kurzor u cíle (zelené plus = kopie) po stisku či puštění klávesy změnil hned,
  i když myš stojí, vloží panel při změně kláves do fronty událostí umělé
  nepatrné pohnutí myší (bez něj se kurzor měnil až s dalším pohybem). Jen
  soubory z lokálního disku (ne z archivu či FTP/SFTP).
- **Přetažení myší mezi panely:** položky lze přetáhnout do druhého panelu
  (i do panelu jiného okna) se stejnými pravidly jako ve Finderu: na stejném
  disku se přesunou, s ⌥ zkopírují; na jiný disk nebo na FTP/SFTP server se
  zkopírují, s ⌘ přesunou (kurzor se zeleným plus = kopie). Při konfliktu se
  zeptá přepsat / přeskočit. Zdrojem může být jen lokální disk; do téhož
  adresáře se netáhne.
- **Přetažení myší do podadresáře:** pustí-li se položky nad řádkem adresáře
  (i „..“) v libovolném panelu – také v tom, ze kterého se táhne – vloží se
  do tohoto adresáře; cílový řádek během tažení orámuje barva zvýraznění
  systému. Platí stejná pravidla a klávesy jako jinde: na stejném disku
  přesun, s ⌥ kopie; na jiný disk kopie, s ⌘ přesun. Totéž funguje pro
  soubory přetažené z jiné aplikace. Adresář nelze pustit sám do sebe ani do
  svého podadresáře; nad souborem či prázdným místem platí adresář panelu.
- **Přetažení myší do panelu:** pro soubory a adresáře přetažené z jiné
  aplikace (Finder a další) do adresáře panelu, nad kterým se pustí, platí
  totéž: ze stejného disku se přesunou, s ⌥ zkopírují; z jiného disku (a na
  FTP/SFTP server) se zkopírují, s ⌘ přesunou. Stav kláves si panel čte i sám,
  takže se kurzor (zelené plus) změní hned po stisku klávesy, i když myš stojí
  a zdrojová aplikace o klávese ještě nedala vědět. Přijímají se i přislíbené
  soubory (příloha z Mailu, fotka z Fotek, obrázek z prohlížeče) – ty zapisuje
  zdrojová aplikace, proto jen jako kopie do adresáře na lokálním disku. Do
  archivu přetáhnout nelze (je jen pro čtení).
  U souboru přetaženého (nebo vloženého ze schránky) ze složky, kterou macOS
  nedovolí vypsat – typicky z Koše bez Plného přístupu k disku – se čte jen
  soubor sám, složka se nevypisuje; odepře-li systém i soubor, hlášení poradí
  povolit MicroCommander v Nastavení systému › Soukromí a zabezpečení › Plný
  přístup k disku.
- **Automatické obnovení panelu:** panel sleduje svůj adresář na lokálním
  disku a po změně zvenku (jiná aplikace, Finder, terminál, druhý panel) se
  zhruba do půl vteřiny sám tiše obnoví (velký adresář méně často, nejpozději
  po 5 s) – bez hlášení „Načítám…“ a bez posunu výpisu; kurzor i označení
  zůstávají. Projeví se tak i přesun dokončený Finderem až po potvrzení jeho
  dialogu. Obnovení počká během operace s dialogem, při přejmenování v panelu,
  při otevřené nabídce či tažení myší a když panel není vidět (terminál přes
  celé okno). Sleduje se přibývání, mizení a přejmenování položek; změnu
  velikosti či času existujícího souboru ukáže až ⌘R. V archivu, na FTP/SFTP
  a na discích, které změny nehlásí (některé síťové), zůstává ruční obnovení.
- **Další:** ⌘R obnovit, ⌘U prohodit panely, klik na záhlaví sloupce
  řadí, pravé tlačítko – kontextové menu (schránka souborů, operace, Zobrazit
  ve Finderu (⇧F3, označené položky, v archivu soubor archivu), Kopírovat cestu;
  na položce „..“ platí poslední dvě pro adresář panelu – Finder ho otevře v okně).
- **Vestavěný terminál** (místo dřívější příkazové řádky): pod panely je jeden
  řádek skutečného terminálu s login shellem uživatele (`$SHELL`, prompt
  shellu, historie a doplňování shellu, barvy, interaktivní programy, dotazy
  na heslo). **⌘F12** (Příkazy › Terminál na celé okno, ikona šipek na
  nástrojové liště – po roztažení se otočí dovnitř) ho roztáhne na celou
  plochu okna pod nástrojovou lištou – panely a lišta disků se skryjí – a druhý
  stisk vrátí jeden řádek a fokus aktivnímu panelu (i když byl předtím
  v řádku terminálu). Terminál má pořád velikost celé plochy, v řádku je
  z něj jen vidět řádek s kurzorem: výstup příkazu spuštěného z řádku je po
  ⌘F12 vidět celý a programy mají správné rozměry. Na celé okno se terminál
  přepne i sám: Enterem odeslaný příkaz z řádku (rozepsaný řádek nebo vstup
  běžícímu programu; prázdný Enter u promptu ne), vložení víceřádkového textu
  (spustí se) a klik na záložku v liště záložek; zpět na řádek vrací ⌘F12.
  - **Fokus:** ⌃Tab (⌘Tab) nebo klik přepne mezi panelem a řádkem terminálu.
    V řádku patří aplikaci F-klávesy a zkratky s ⌘ (F5 kopíruje i z terminálu),
    PgUp/PgDn listují panelem; vše ostatní dostane shell (Tab doplňuje, šipky
    listují historií, ⌃C, ⌃R…, ⌥ píše znaky české klávesnice). V terminálu
    přes celé okno dostane program všechny klávesy včetně F-kláves (mc, htop,
    vim) – aplikaci zůstává jen ⌘F12, zkratky záložek terminálu a ⌘N; příkaz
    nad panely zvolený z menu
    nebo tlačítkem lišty nejdřív vrátí panely.
  - **Adresář:** shell jde za aktivním panelem – po změně adresáře (i přepnutí
    panelu Tabem) aplikace do nečinného shellu s prázdným řádkem napíše `cd`
    (začíná mezerou, takže nejde do historie, a po sobě svůj řádek smaže);
    běží-li v terminálu program nebo je na řádku rozepsaný příkaz, počká se.
    Naopak `cd` v terminálu přesune aktivní panel a po doběhnutí každého
    příkazu se oba panely obnoví. V archivu a na FTP/SFTP zůstává shell
    v posledním lokálním adresáři.
  - **⌃↩** vloží na řádek terminálu vždy celou cestu položky pod kurzorem
    (soubor na prázdném řádku Enter rovnou spustí; v archivu a na FTP/SFTP jen
    jméno) a předá mu fokus. ⌃[ / ⌃] vloží cestu levého/pravého panelu a také
    předají fokus řádku terminálu, Escape v panelu smaže rozepsaný řádek
    terminálu.
  - Shell, který skončí (`exit`, ⌃D), se spustí znovu v adresáři aktivního
    panelu. Barvy terminálu se řídí barevným schématem panelů. **zsh** dostane
    přes `ZDOTDIR` integrační `.zshenv` (uložený v
    `~/Library/Application Support/MicroCommander/zsh`), který vrátí původní
    `ZDOTDIR`, načte váš `.zshenv` a před promptem zapne `HIST_IGNORE_SPACE`
    a ohlásí adresář (OSC 7, kvůli cestám přes symbolické odkazy); bash má
    `HISTCONTROL=ignoreboth`, pokud ho prostředí nenastavuje jinak.
  - **Záložky:** ⌘T (Příkazy › Nová záložka terminálu, ikona na nástrojové
    liště) přidá další terminál s vlastním shellem v adresáři aktivního
    panelu. S jedinou záložkou vypadá terminál jako dřív; teprve se dvěma
    a více se nad ním objeví úzká lišta záložek (pořadí a adresář shellu,
    klik vybere, × zavře, + přidá) – pod panely i v celém okně. ⌥⌘→ / ⌥⌘←
    přepínají záložky, s fokusem v terminálu vybere ⌘1–⌘8 záložku podle
    pořadí a ⌘9 poslední (jako v Safari), ⇧⌘W zavře vybranou (i `exit` v jejím shellu); poslední
    záložka zůstává. Za panelem jde a panel vede jen vybraná záložka, shelly
    ostatních běží dál na pozadí.
  - **Výběr myší** (tažení, dvojklik na slovo, trojklik na řádek, ⇧klik
    rozšíří) se po puštění tlačítka rovnou zkopíruje do schránky jako
    v xtermu; prostý klik výběr zruší a schránku nechá být.
  - Kurzor terminálu trvale svítí (neblikající blok).
  - F9 dál otevírá aplikaci Terminal v adresáři panelu.
- **Více oken:** ⌘N (Soubory › Nové okno, Okno › Nové okno, ikona na nástrojové
  liště, také nabídka ikony v Docku) otevře další
  hlavní okno ve stejných adresářích jako to aktuální; každé okno má vlastní
  panely, připojení i terminál. Příkazy z menu provádí naposledy aktivní okno,
  přepínat mezi nimi jde v menu Okno (⌘W okno zavře, poslední zavřené okno
  ukončí aplikaci). Skryté soubory, zkratky a barvy platí pro všechna okna;
  polohu si pamatuje první okno a pro příští spuštění se ukládají adresáře
  naposledy aktivního (zavíraného) okna.
- **Zaheslované archivy:** šifrované položky mají v atributech „E“ (info řádek
  „šifrováno“). Při F3/Enter, F5/F6 nebo ⌥F6 ze zaheslovaného ZIP se aplikace
  zeptá na heslo (jednou pro otevřený archiv); při chybném hesle se zeptá
  znovu a operaci zopakuje.
- **⌥F5 Zabalit do ZIP:** vlastní dialog ve stylu Salamandera (ne systémový
  dialog uložení, který běží mimo aplikaci a z klávesnice se ovládat nedá).
  Pole **Zabalit … do:** s cestou k archivu (výchozí protější panel; relativní
  cesta vůči němu, `~` = domovský adresář, bez přípony se doplní `.zip`),
  **Procházet…** vybere adresář, šifrování Bez šifrování / **AES-256** /
  ZipCrypto s heslem a potvrzením (prázdné nebo neshodné heslo dialog nepustí
  dál) a **Přesunout do archivu (originály smazat)** – po úspěšném zabalení
  originály trvale smaže (jen ze zapisovatelného zdroje; archiv nejde uložit do
  přesouvaného adresáře, a když selže až mazání, hotový archiv zůstane).
  Existující archiv se před přepsáním potvrdí, neexistující cílový adresář
  dialog ohlásí. Enter odešle dialog z kteréhokoli pole.
- **Dialogy z klávesnice:** v dialozích operací a dotazů (kopírování, přesun,
  mazání, hlášení, ⌥F5 Zabalit) prochází Tab / Shift+Tab
  všechna pole, seznamy, zaškrtávátka i tlačítka (i při vypnuté Navigaci
  klávesnicí v systému); Enter stiskne tlačítko, na kterém je fokus (jinak
  výchozí), mezerník také, Escape dialog zavře.
- **O aplikaci** (aplikační menu): tlačítka **Webová stránka**, **Zdrojový kód
  na GitHubu**, **Nahlásit chybu na GitHubu** (issues), **Web autora** (https://svopex.eu) a **Poslat e-mail** (otevře
  poštovního klienta s kontaktní adresou, která se v okně nezobrazuje; ve zdrojovém
  kódu je obrácená a v base64, aby ji roboti nenašli). Tlačítka otevřou prohlížeč
  nebo poštu, okno zůstane otevřené, a když se nevejdou do řádku, zalomí se.
  Autor (© 2026 Svopex – https://svopex.eu); verze a číslo sestavení, git commit a datum
  sestavení (doplňuje je Makefile do `Info.plist`), architektura (nativně /
  přes Rosettu), verze jádra salcore a SwiftTerm, nejstarší podporovaný macOS;
  o systému verze macOS s číslem sestavení, model Macu, procesor a počet jader,
  paměť, jazyk a cesta k aplikaci. Tlačítko **Kopírovat informace** dá vše do
  schránky (k hlášení chyb).
- Dialogy: Enter potvrdí, Escape zruší. Všechna hlášení a dotazy (chyby,
  upozornění, potvrzení, dotaz na heslo, O aplikaci) mají vlastní vzhled
  aplikace ve stylu Salamandera – ikona, tučný nadpis, text a tlačítka uprostřed –
  místo systémového okna; zobrazují se jako sheet nad oknem, ze kterého vzešly.
  Systémové zůstávají jen dialogy výběru souboru. Při konfliktu v cíli se UI zeptá:
  přepsat vše / přeskočit existující / zrušit (adresáře se slučují; při přesunu
  přeskočené položky zůstanou ve zdroji). Cílem nemůže být zdrojový adresář
  ani přenášený adresář sám. Dialog průběhu ukazuje u přenosů bajty a procenta,
  u mazání, počítání velikosti a změny atributů počet položek.

### Funkční omezení první verze

- bez pluginů (podle zadání)
- archivy jsou jen pro čtení (nové ZIP lze vytvářet přes ⌥F5 / pack_zip);
  symbolické odkazy uvnitř ZIP se čtou jako soubor s cílem odkazu
- šifrování jen u ZIP (TAR šifrování nemá; 7z/RAR nejsou podporované); heslo se
  drží jen v paměti po dobu otevření archivu; AES-256 ZIP neotevře vestavěná
  Archivační utilita macOS (7-Zip, Keka, WinZip, bsdtar ano)
- F3/Enter nad souborem v archivu či na FTP ho nejprve rozbalí do dočasného
  adresáře (smaže se při ukončení aplikace, zbytky po pádu při dalším
  spuštění); F4 funguje jen na lokálním disku a terminál zůstává v posledním
  lokálním adresáři
- koš funguje jen na lokálním disku, který koš má; v archivu, na FTP/SFTP a na
  discích bez koše (pCloud Drive, svazek Time Machine…) je mazání trvalé
- FTP bez TLS (FTPS není zapojeno)
- SFTP neověřuje klíč serveru proti ~/.ssh/known_hosts (připojí se k jakémukoli
  serveru na dané adrese)
- kořen FTP/SFTP panelu = domovský adresář po přihlášení
- FTP: souběžné příkazy otevírají další spojení (server omezující počet
  spojení na účet je může odmítnout); symbolické odkazy na FTP vytvářet nelze
  a odkaz na adresář se ve výpisu chová jako soubor
- hledání: bez hledání duplicit, protokolu hledání, seznamu ignorovaných
  adresářů a správce uložených nastavení (Windows-only atributy a tagy
  v Upřesnit chybí); hledání v archivech jen na lokálním disku, podle přípony
  souboru a bez archivů vnořených v archivu
- vzdálené VFS (FTP/SFTP) nepodporují předměření celkové velikosti přenosu
  (progress běží bez procent)

### Testy

- `make test` – 51 unit testů jádra (masky, cesty, operace včetně přesunu
  v jednom VFS, konfliktů a přeskakování, symbolických odkazů, odmítnutí
  přenosu do téhož adresáře, kopie z adresáře, který nejde vypsat,
  a úklidu po zrušení, hledání včetně obsahu
  souborů, HEX a regulárních výrazů, hledání v archivech ZIP / TAR / TAR.GZ
  včetně obsahu, poškozeného a zaheslovaného archivu, ZIP včetně adresářových záznamů, TAR
  plain i TAR.GZ včetně rekurzivního rozbalení, dlouhých jmen, PAX hlaviček
  a odkazů, rozpoznání ne-archivů, balení s adresářovou strukturou, AES-256
  a ZipCrypto: bez hesla / chybné / správné heslo, FTP proti minimálnímu
  serveru na 127.0.0.1: přihlášení, výpis MLSD i LIST, paměť výpisu, příkazy
  během přenosu na dalším spojení)
- `make smoke` – end-to-end test vazby Swift↔Rust: otevření VFS, list, copy,
  move (v rámci jednoho VFS jako v aplikaci), mkdir, rename, delete, find,
  výběr podle masky, pack ZIP, probe, otevření ZIP, hledání v archivech
  (jménem i v obsahu), AES-256 ZIP přes
  FFI (kódy chyb hesla) a kompatibilita s libarchive (`bsdtar`) oběma směry:
  náš AES-256 archiv rozbalí bsdtar, AES-256 i ZipCrypto archiv z bsdtar
  přečte jádro
- `make selftest` – UI self-test (vždy česky; Klíčenku nepoužívá – hesla serverů
  se při automatickém běhu nečtou ani neukládají, aby test nezablokoval dotaz macOS
  na přístup ke Klíčence): aplikace si posílá skutečné klávesové události
  a ověřuje kurzor, Space, Tab, rychlé hledání, F7/F5/F8 dialogy (žádné
  zamrznutí), ⌫ s návratem kurzoru, ⌘U, ⌃F (okno hledání: Enter najde položky, Hledat v archivech najde položky uvnitř ZIP a Ukázat zavede panel do archivu, Escape zavře) a F11 (správa serverů) se zavřením Escapem
  a zaheslovaný AES-256 ZIP (Enter do archivu, F5, chybné → správné heslo),
  ⌥F5 Zabalit do ZIP (pořadí Tabu, přesun do archivu, odmítnutí přepsání
  Tabem na Zrušit + Enterem),
  Home/End, ⌥↑/⌥↓, ⌃H (skryté soubory), ⌥1/⌥3/⌥6/⌥2 (režimy) se šipkami;
  test otevírá okno aplikace a posílá jí klávesy – při současné práci
  s počítačem může selhat kvůli ztrátě fokusu, pouštějte ho bez zásahů
- `make keycheck` – Home/End, ⌥↑/⌥↓ a systémové příkazy začátek/konec
  dokumentu ve všech šesti režimech s 500 soubory v okně skutečné velikosti
  (kurzor na „..“ / poslední položku a zůstane vidět), cyklení a změna pořadí
  v nabídce disků, řazení míst podle uloženého pořadí, uložené FTP/SFTP servery (název, adresa, potřeba hesla,
  uložení do JSON), vestavěný terminál se skutečným shellem uživatele (shell
  jde za adresářem panelu, vložené `cd` po sobě smaže řádek, `cd` v shellu
  přesune panel, ⌘F12 roztáhne terminál a vrátí jeden řádek; volitelné snímky
  obou režimů `SAL_TERMINAL_SNAPSHOT=/cesta/predpona`), záložky terminálu
  (lišta jen při dvou a více záložkách), vrstvy lišty F-kláves a schránka
  souborů (zkratky ⌘C / ⌘X / ⌘V, kontextové menu, čtení souborů ze schránky,
  vložení z více adresářů, duplikát v témže adresáři, přesun, registrace
  panelu pro přetažení – systémové schránky se nedotkne), tažení mezi panely
  (odmítnutí tažení do téhož panelu, puštění na podadresář v témže panelu,
  přesun na stejném svazku, kopie s ⌥,
  přesun s ⌘, zúžení nabídky podle držených kláves, umělé pohnutí myší při
  změně klávesy během tažení ven), zkratky trvalého mazání (⇧F8, ⌘F8), koš
  podle svazku a automatické obnovení panelu po změně adresáře zvenku;
  běží bez zobrazení okna, nepřebírá fokus
- diagnostika kláves: `defaults write com.github.svopex.microcommander keyLog -bool YES`
  zapíše každý stisk (kód klávesy, znak, modifikátory, fokus) do
  `~/Library/Logs/MicroCommander/keys.log`; vypnutí `defaults delete com.github.svopex.microcommander keyLog`
- `make sftp-test` – SFTP end-to-end: spustí dočasný `sshd` jen na 127.0.0.1
  (pod uživatelem, vlastní konfigurace, volný port), vygeneruje klíče a ověří
  přihlášení ed25519 bez hesla / s heslem (bez hesla, chybné, správné), RSA PEM,
  ECDSA, ssh-agent, odmítnutý klíč a chybějící soubor, vždy se zápisem, čtením
  a smazáním souboru (včetně odkazu na adresář – jeho cíl musí zůstat); totéž
  přes FFI (Swift). Systémové Vzdálené přihlášení se
  nemění, vše se po testu uklidí
- vývojářský snímek okna: `SAL_SNAPSHOT=/cesta.png build/MicroCommander.app/Contents/MacOS/MicroCommander`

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

## Verze a historie změn

Aktuální verze je **0.10.0**. Verze se číslují podle [sémantického verzování](https://semver.org/lang/cs/)
`HLAVNÍ.VEDLEJŠÍ.OPRAVA`: opravy zvyšují poslední číslo, nové funkce prostřední,
nekompatibilní změny (např. formátu nastavení) první; do 1.0.0 nejsou formáty stabilní.

- Číslo verze je jen v `app/Info.plist` (`CFBundleShortVersionString`). Číslo
  sestavení (`CFBundleVersion`) doplní Makefile jako počet commitů, k tomu commit
  a datum sestavení; vše ukazuje okno O aplikaci.
- Historie změn je v [CHANGELOG.md](CHANGELOG.md) (česky) a [CHANGELOG.en.md](CHANGELOG.en.md)
  (anglicky). Makefile je kopíruje do balíčku a aplikace je zobrazí v jazyce rozhraní
  v O aplikaci › **Historie změn** (formát: jen nadpisy `#`/`##`/`###`, odrážky `- `
  a odstavce, každá položka na jednom řádku).
- **Každou změnu viditelnou pro uživatele (funkce, oprava, změna ovládání) je nutné zapsat
  do changelogu** jedním řádkem do obou souborů ve stejném commitu, do sekce
  `## Připravovaná verze` (`## Upcoming version`) nahoře (chybí-li, vytvořit). Refaktoring,
  testy a úpravy jen webu nebo README se nezapisují.
- Vydání jen na pokyn autora: sekci přejmenovat na `## X.Y.Z – RRRR-MM-DD`, zvýšit verzi
  v `Info.plist` a v tomto README, commitnout, přidat tag `vX.Y.Z` a pushnout i tag
  (`git tag v0.8.0 && git push origin v0.8.0`).

## Postup při změnách

- **Po každém commitu a push aplikaci znovu přeložit** (`make app`) – changelog i verze
  se do balíčku kopírují při sestavení, jinak O aplikaci ukazuje starou verzi a historii.
- Před commitem zkontrolovat, zda README odpovídá změnám; u refaktoringu, testů
  a kosmetiky ho neměnit. Podrobnosti patří do nápovědy F1, changelogu nebo komentářů v kódu.
- Větší změny (nová funkce, změna ovládání či chování) promítnout ve stejném commitu
  i do webu: `index.html` (česky) a `en/index.html` (anglicky); drobné opravy a refaktoring ne.

## Funkce

- **Panely** jako v Salamanderu: řádek adresáře s volným místem, sloupce
  Jméno/Přípona/Velikost/Datum/Čas/Atr, kurzor oddělený od označení, informační řádek;
  režimy Stručný, Podrobný, Ikony, Miniatury, Dlaždice a Typy, skryté soubory,
  rychlé hledání psaním, historie, automatické obnovení po změně zvenku, víc oken.
- **Virtuální souborové systémy:** lokální disk, archivy ZIP/TAR/TAR.GZ/7z/RAR a samostatný .gz (jen čtení,
  i zaheslované ZIP AES/ZipCrypto, 7z a RAR AES i se šifrovanými jmény – heslo se zadá
  už při vstupu, RAR i vícedílné; odznak „C“ za jménem archivu či položky: červený =
  ZipCrypto/starý RAR nebo jen část šifrovaná, zelený = AES (zámek = i šifrovaná jména), šedý
  přeškrtnutý = bez hesla (TAR, GZ vždy), oranžový „!“ = nejde přečíst; klik vysvětlí), FTP a SFTP (heslo, soubor s klíčem, ssh-agent),
  sdílené složky sítě Windows (SMB, připojené do `/Volumes`); kopie, přesun a mazání mezi libovolnou dvojicí.
- **Operace:** kopírování a přesun s dialogem cíle, mazání do koše i trvalé,
  přejmenování v panelu, Duplikovat, Zabalit (⌥F5: výchozí ZIP, i AES-256; 7z s AES-256
  a šifrovanými jmény; TAR, TAR.GZ – formát přepne i přípona v cestě; odkazy jako odkazy), rozbalení, Změnit
  atributy, Oprávnění, Vlastnosti, Obsazené místo, Informace o jednotce, Porovnat adresáře.
- **Hledání:** nemodální okno podle Salamandera – masky (`*`, `?`, `#`, `;`, `|`),
  obsah souborů (text, HEX, regulární výraz), atributy, velikost, datum, hledání
  v archivech; s nalezenými položkami lze pracovat jako v panelu.
- **Schránka a tažení myší:** soubory přes ⌘C / ⌘X / ⌘V (i s Finderem), tažení mezi
  panely, do podadresáře, ven do jiných aplikací i dovnitř podle zvyklostí macOS
  (stejný disk přesun, s ⌥ kopie; jiný disk kopie, s ⌘ přesun).
- **Vestavěný terminál** (SwiftTerm): řádek s login shellem pod panely, na celé okno,
  záložky; shell jde za aktivním panelem a `cd` v shellu přesune panel.
- **Nabídka disků:** disky, vlastní adresáře, uložené FTP/SFTP servery a sdílené složky ve volném
  pořadí, skrývání, zkratky ⌘0–⌘9; dialog Upravit nabídku disků (i úprava položek). Svazek s odkazem
  v `~` (`~/DataDisk` → `/Volumes/DataDisk`) i adresář na něm se otevře přes odkaz, `..` pak vede do `~`.
- **FTP/SFTP servery:** seznam uložených serverů, hesla v Klíčence (služba
  „MicroCommander FTP/SFTP“), každý panel může být připojený k jinému serveru.
- **Síť Windows (⇧F11):** uložené sdílené složky (`\\POČÍTAČ\složka`, uživatel nebo
  účet Microsoft, doména, host), heslo v Klíčence („MicroCommander SMB“); připojení
  přes NetFS jako ve Finderu, bez jména složky výběr ze seznamu; F12 svazek odpojí,
  při ukončení aplikace se jí připojené složky odpojí.
- **Nastavení** ve stylu Konfigurace Salamandera: panely (písmo panelu, písmo okna), barevná schémata (macOS,
  Open Salamander, Windows Explorer, Norton Commander, DOS Navigator), lišta mezi
  panely, všechny klávesové zkratky, uložení do souboru JSON a načtení z něj
  (i s FTP/SFTP servery, sdílenými složkami a nabídkou disků, hesla na přání); volby se projeví hned, Zrušit je vrátí.
- **Dialogy ve stylu Salamandera** ovladatelné z klávesnice (Tab přes všechny prvky,
  Enter, Escape); systémové zůstávají jen dialogy výběru souboru.
- **O aplikaci:** verze, sestavení a systém (Kopírovat informace), odkazy na web,
  GitHub a autora, Historie změn.

## Ovládání

Klávesy odpovídají Salamanderu, Ctrl zkratky mají i variantu s ⌘. F-klávesy na Macu
vyžadují Fn (nebo volbu „Používat F1, F2 atd. jako standardní funkční klávesy“).
Úplný přehled je ve F1, zkratky jdou změnit v Nastavení › Klávesnice.

| Klávesa | Příkaz |
|---|---|
| Enter / ⌘Enter | otevřít (adresář, archiv, soubor; skript s `+x` v terminálu) / systémově |
| ⌫, Tab, ⌥← / ⌥→ | nadřazený adresář, druhý panel, historie |
| Space / Insert, ⌘A, Num + / − / * | označit, vše, podle masky, invertovat |
| F2, F3, F4, ⇧F4 | přejmenovat, prohlížeč, editor, nový soubor |
| F7 / ⌘F, ⌘G / ⇧⌘G (v prohlížeči F3) | hledat v textu, další / předchozí výskyt |
| F5, F6, F7 | kopírovat, přesunout, nový adresář |
| F8 / ⇧F8 (⌘F8) | smazat do koše / trvale |
| F9, F10, F11, ⇧F11, F12 | Terminal, ukončit, FTP/SFTP servery, síť Windows, odpojit / zavřít archiv |
| ⌘F12, ⌘T, ⌃Tab | terminál na celé okno, nová záložka, panel ↔ terminál |
| ⌃↩, ⌃[ / ⌃] | cesta položky / levého či pravého panelu do terminálu |
| ⌥F1 / ⌥F2 | nabídka disků vlevo / vpravo |
| ⌥F5 / ⌥F6 | zabalit do ZIP / rozbalit do druhého panelu |
| ⌃F (⌥F7), ⌥F10, ⌃F10 | hledat, obsazené místo, porovnat adresáře |
| ⌘F1, ⌘F2, ⌃P, ⌥↩ | informace o jednotce, atributy, oprávnění, vlastnosti |
| ⌃F3–⌃F6, ⌘R | řazení (jméno, přípona, čas, velikost), obnovit |
| ⌘. / ⌘⇧. | adresář do druhého panelu / z druhého panelu |
| ⇧F7 (⌘G), ⇧F3, ⌥⌘C | zadat cestu, zobrazit ve Finderu, cesta do schránky |
| ⌘U, ⌘D, ⌥1–⌥6, ⌃H | prohodit panely, duplikovat, režim zobrazení, skryté soubory |
| ⌘N, ⌘0–⌘9, ⌘, | nové okno, místo z nabídky disků, nastavení |

## Build a spuštění

Vyžaduje Rust (cargo v `~/.cargo/bin`) a Xcode Command Line Tools (swiftc); cíl je
macOS 13+ (minimum z `LSMinimumSystemVersion` v `app/Info.plist`). První `make` stáhne
[SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) (MIT, verze připnutá v Makefile)
do `vendor/SwiftTerm` a přeloží ho jako statickou knihovnu.

```
make            # jádro (release) i aplikace: build/MicroCommander.app
make run        # sestaví a spustí aplikaci
make test       # unit testy jádra (cargo test)
make smoke      # end-to-end test FFI vrstvy (Swift CLI binárka)
make selftest   # self-test UI: aplikace si posílá klávesy (nesahat na počítač)
make keycheck   # kontrola kláves, nabídky disků, terminálu a schránky bez okna
make sftp-test  # SFTP proti dočasnému lokálnímu sshd (klíče, agent, heslo)
make icon       # znovu vykreslí ikonu do app/AppIcon.icns
make clean      # smaže build/
```

`make` aplikaci podepíše certifikátem `MicroCommander Dev`, pokud je v klíčence, aby
macOS po každém buildu znovu nežádal o přístup ke složkám ([CODESIGNING.md](CODESIGNING.md)).
Nastavení je v předvolbách `com.github.svopex.microcommander`. Diagnostika kláves:
`defaults write com.github.svopex.microcommander keyLog -bool YES` → `~/Library/Logs/MicroCommander/keys.log`.
Snímek okna: `SAL_SNAPSHOT=/cesta.png SAL_LANG=cs|en build/MicroCommander.app/Contents/MacOS/MicroCommander`.

## Architektura

```
app/   Swift/AppKit UI   – tenké UI: panely, příkazy, dialogy, terminál
       ↓ C ABI (core/include/microcommander.h)
core/  salcore (Rust)    – veškerá logika: VFS, operace, hledání, archivy, FTP/SFTP
```

- **Jádro** (`core/crates/salcore`): trait `Vfs` (`local.rs`, `zipfs.rs`, `tarfs.rs`,
  `sevenzfs.rs` a `rarfs.rs` s dekodérem ve vlákně přes `pump.rs`, `ftp.rs` s poolem
  spojení, `sftp.rs`), operace mezi VFS po 256 KiB s průběhem a zrušením (`ops.rs`), masky
  (`mask.rs`), hledání (`find.rs`), balení ZIP, 7z a TAR (`pack.rs`), gzip (`gzfs.rs`), hlášky (`i18n.rs`)
  a C ABI (`ffi.rs`, panika se zachytí). 7z: crate `sevenz-rust2`, RAR: `rar-rs` (čistý Rust).
- **UI** (`app/Sources`): `Core.swift` obálka C ABI, `Panel*.swift` a `FileGridView.swift`
  panely, `WindowController.swift` okno a příkazy, `Dialogs.swift` dialogy a nabídka
  disků, `TerminalPane.swift` terminál, `FindWindow.swift` hledání, `Settings.swift`,
  `KeyBindings.swift`, `ColorScheme.swift`, `Servers.swift`, `Network.swift`, `Places.swift`, `Bars.swift`,
  `Attributes.swift`, `Encryption.swift`, `Permissions.swift`, `DriveInfo.swift`, `OccupiedSpace.swift`,
  `Localization.swift`, `About.swift`, `Changelog.swift`, `SelfTest.swift`, `main.swift`.
- **Další:** `tests/` (smoke test FFI, SFTP test), `tools/` (ikona, kontrola překladů,
  screenshot pro web), `fetch-samandarin.sh` stáhne původní Windows zdrojáky do
  `samandarin/` (jen lokální reference, mimo repozitář).

## Jazyk rozhraní

Aplikace je česky a anglicky (Nastavení › Obecné: Podle systému / Čeština / English,
projeví se po restartu). Zdrojové texty jsou česky a slouží jako klíče: ve Swiftu
`tr("text")`, `tr("Smazat %@?", name)`, `plural(n, …)`, `trc("kontext", "text")`,
překlady v `app/Locales/en/*.json`; v jádře `tr` / `trf` a tabulka `EN` v `i18n.rs`.
Úplnost kontroluje `python3 tools/i18n_check.py`. Self-test běží vždy česky.

## Testy

- `make test` – unit testy jádra: masky, cesty, operace a konflikty, odkazy, hledání
  včetně obsahu a archivů, ZIP/TAR/7z/RAR, AES-256 a ZipCrypto, FTP proti lokálnímu serveru.
- `make smoke` – vazba Swift↔Rust včetně ZIP s heslem a kompatibility s `bsdtar`.
- `make selftest` – UI test skutečnými klávesami (dialogy, F5/F8, hledání, ZIP).
- `make keycheck` – klávesy ve všech režimech, nabídka disků, servery, terminál,
  schránka, tažení myší, koš a automatické obnovení; bez okna a bez fokusu.
- `make sftp-test` – přihlášení ed25519/RSA/ECDSA, s heslem i přes ssh-agent.

## Web

GitHub Pages z kořene větve `main`: `index.html` (česky) a `en/index.html` (anglicky,
assety přes `../site/`) s obsahem 1:1, přepínačem CS / EN a motivu (`site/theme.js`).
- Po změně v `site/` zvýšit `?v=` u odkazů na CSS a JS v obou stránkách (cache).
- JSON-LD `FAQPage` musí odpovídat viditelným odpovědím v `#faq`; při změně obsahu
  aktualizovat `lastmod` v `sitemap.xml`.
- E-mail je v `data-email` obrácený a v base64 (stejně v `About.swift`).
- Screenshoty: `SAL_SNAPSHOT` + `tools/compose_screenshot.py`, WebP přes `cwebp -q 85`.
- `632709df962ce1f96f4daba2fbbb760d.txt` je klíč IndexNow – nemazat ani neměnit;
  `robots.txt` je v repozitáři [svopex.github.io](https://github.com/svopex/svopex.github.io).

## Omezení

- bez pluginů; archivy jen pro čtení (nové ZIP, 7z, TAR a TAR.GZ přes ⌥F5), RAR nejde vytvářet;
  ZIP, který nejde přečíst (např. nad 4 GB bez ZIP64), Enter nabídne rozbalit přes `ditto`
- soubor z archivu či FTP se pro F3/Enter rozbalí do dočasného adresáře; F4 jen lokálně
- koš jen na lokálních discích, které ho mají; jinde je mazání trvalé
- FTP bez TLS; SFTP neověřuje klíč serveru proti `~/.ssh/known_hosts`
- u FTP/SFTP průběh přenosu bez procent; hledání v archivech jen na lokálním disku

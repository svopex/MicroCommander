# Instrukce pro tento projekt

## Dokumentace

- `README.md` průběžně aktualizuj: při každé změně, která mění chování aplikace, ovládání,
  zobrazení v grafu, nastavení, strategii, export, spuštění nebo strukturu
  projektu, uprav odpovídající část `README.md` ve stejném commitu.
- `README.md` má nejvýše 200 řádků. Piš stručně (přehled, ne vyčerpávající popis
  každé volby); když by nová informace délku překročila, zkrať nebo slouč jiné části.
  Podrobnosti patří do nápovědy F1, do `CHANGELOG*.md` nebo do komentářů v kódu.
- Před commitem zkontroluj, zda `README.md` odpovídá změnám v commitu; pokud úprava není
  potřeba (refaktoring, testy, kosmetika), README neměň.
- Při větších změnách (nová funkce, změna ovládání nebo chování, které stojí za zmínku
  uživatelům) aktualizuj i web: `index.html` (česky) a `en/index.html` (anglicky)
  ve stejném commitu. Drobné opravy a refaktoring web neměň.

## Verze a historie změn

- Verze se číslují sémanticky (`HLAVNÍ.VEDLEJŠÍ.OPRAVA`), číslo verze je jen v `app/Info.plist`
  (`CFBundleShortVersionString`); číslo sestavení doplňuje Makefile (počet commitů).
- Každou změnu viditelnou pro uživatele (funkce, oprava, změna ovládání) zapiš ve stejném
  commitu jedním řádkem do `CHANGELOG.md` (česky) i `CHANGELOG.en.md` (anglicky) do sekce
  `## Připravovaná verze` / `## Upcoming version` nahoře (sekci vytvoř, pokud chybí).
  Refaktoring, testy a úpravy jen webu nebo README se nezapisují.
- Formát changelogu zobrazuje aplikace (O aplikaci › Historie změn): jen nadpisy `#`, `##`,
  `###`, odrážky `- ` a odstavce, každá položka na jednom řádku.
- Vydání verze jen na pokyn uživatele: sekci přejmenuj na `## X.Y.Z – RRRR-MM-DD`, zvyš verzi
  v `Info.plist` a v `README.md`, commitni a přidej tag `vX.Y.Z` (pushni i tag).

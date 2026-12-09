# Historie změn

## 0.10.0 – 2026-12-10

- Nabídka disků: vlastní adresář na svazku s odkazem v domovském adresáři (např. /Volumes/DataDisk/Zaloha při odkazu ~/DataDisk) se ukládá, zobrazuje a otevírá přes odkaz (~/DataDisk/Zaloha), takže „..“ vede do domovského adresáře; platí i pro dříve přidané adresáře.
- Upravit nabídku disků: tlačítko Upravit… a dvojklik na řádek – u vlastního adresáře změna názvu i cesty (s Procházet…, pořadí, skrytí a zkratka zůstanou), u FTP/SFTP serveru a sdílené složky otevře jejich dialog s předvybranou položkou.

## 0.9.1 – 2026-12-09

- Oprava: Zabalit (⌥F5) skončilo chybou „Soubor nebo adresář nebyl nalezen“ u adresáře s nefunkčním symbolickým odkazem. Symbolické odkazy se teď do ZIP, 7z i TAR balí jako odkazy (stejně jako při kopírování), takže balení nezastaví ani nefunkční odkaz, ani odkaz na nadřazený adresář; odkazy v ZIP a 7z se při rozbalení či kopírování z archivu obnoví jako odkazy.

## 0.9.0 – 2026-12-09

- Archivy 7z a RAR se otevírají jako adresář (Enter, ⌥F6 rozbalit, hledání v archivech): 7z s metodami LZMA/LZMA2, PPMd, BZip2, Deflate a filtry BCJ, RAR 1.5–4.x i RAR5 včetně solidních a vícedílných archivů. Zaheslované archivy (AES-256, u RAR 3/4 AES-128) se čtou po zadání hesla; archiv se šifrovanými jmény souborů se na heslo zeptá už při vstupu. Soubory .7z a .rar mají v panelu ikonu archivu jako ZIP.
- Zabalit (⌥F5) umí kromě ZIPu i 7z (LZMA2, solidní bloky) se šifrováním AES-256 a volitelně i jmen souborů. Výchozí zůstává ZIP, formát přepne popup Formát nebo přípona .zip/.7z v cestě; dialog jde dál celý ovládat klávesnicí.
- Zabalit (⌥F5) umí i TAR a TAR.GZ (bez šifrování, s unixovými právy); samostatný soubor .gz (bez TAR uvnitř) se otevře jako archiv s jediným rozbaleným souborem.
- Odznak šifrování „C“ za jménem mají kromě ZIPu i soubory .7z a .rar (zelený = AES, zelený zámek = šifrovaná i jména souborů; červený = stará šifra RAR nebo jen část šifrovaná; šedý přeškrtnutý = bez hesla; oranžový „!“ = nejde přečíst) a šedý přeškrtnutý i .tar, .tar.gz a .gz, které šifrování neumí.

## 0.8.0 – 2026-12-09

- Nastavení › Panely: tlačítko „Písmo panelu“ (jako v Salamanderu) mění písmo a velikost jmen v seznamu souborů; nabídka Výchozí písmo / Vlastní písmo… (dialog s výběrem písma, řezu a velikosti 8–72 pt a ukázkou ve skutečné velikosti), náhled ukazuje velikost a jméno písma. Text je v řádku svisle na střed, ikony souborů a odznaky šifrování rostou s písmem, výška řádků, šířky sloupců Podrobného režimu i buňky režimů Ikony, Miniatury a Dlaždice se písmu přizpůsobí; písmo se ukládá i do souboru s nastavením.
- Nastavení › Hlavní okno: tlačítko „Písmo okna“ (stejně jako Písmo panelu) mění písmo a velikost nástrojové lišty, lišty mezi panely, řádku adresáře, informačního řádku, lišty a nabídky disků, terminálu a lišty F-kláves; s velikostí rostou i jejich ikony a lišty.
- Nastavení: změny voleb (skryté soubory, lišta, barevné schéma, písmo…) se v panelech projeví hned, OK je potvrdí a Zrušit nebo zavření okna je vrátí; klávesové zkratky a připojení se ukládají až tlačítkem OK.

## 0.7.0 – 2026-12-06

- Zabalit do ZIP (⌥F5): zaškrtávátko „Zobrazit heslo“ ukáže zadané heslo i jeho potvrzení čitelně (aktivní jen se šifrováním).

## 0.6.0 – 2026-12-06

- ZIP, který nejde přečíst (poškozený, neúplný, nad 4 GB bez záznamů ZIP64, rozdělený na díly…), má za jménem oranžový vykřičník s popisem problému. Enter ani ⌥F6 ho už nepředají potichu Archivnímu nástroji: ukážou popis problému a nabídnou rozbalení nástrojem ditto do nové složky ve vestavěném terminálu, kde je vidět každý rozbalovaný soubor.
- ZIP archiv bez hesla má za jménem šedý přeškrtnutý odznak „C“; klik na něj vysvětlí, že obsah přečte kdokoli, a doporučí šifrování AES-256.
- Šifrované ZIP archivy mají za jménem odznak „C“ – v adresáři u souboru .zip i u položek uvnitř archivu: červený = slabé šifrování ZipCrypto nebo jen část souborů šifrovaná, zelený = AES (128/192/256); nešifrované symbolické odkazy (obsahují jen cíl odkazu) odznak nezčervenají. Klik na odznak ukáže vysvětlení (u částečně šifrovaného archivu i příklady nešifrovaných souborů), informační řádek uvádí metodu šifrování. Na síťových svazcích se šifrování souborů .zip nezjišťuje.

## 0.5.0 – 2026-12-04

- Nabídka disků: svazek, na jehož kořen vede symbolický odkaz z domovského adresáře (např. ~/DataDisk → /Volumes/DataDisk), se otevře přes cestu odkazu – „..“ z něj vede do domovského adresáře; cesta odkazu je vidět v nabídce i v Upravit nabídku disků.

## 0.4.0 – 2026-12-04

- Prohlížeč F3: hledání v textu – F7 nebo ⌘F otevře vyhledávací lištu, ⌘G / ⇧⌘G skočí na další / předchozí výskyt, Escape lištu zavře.

## 0.3.0 – 2026-11-30

- Nastavení › Uložit do souboru… / Načíst ze souboru… přenáší i FTP/SFTP servery, sdílené složky sítě a nabídku disků (vlastní adresáře, pořadí, skrytí, zkratky ⌘0–⌘9); hesla z Klíčenky jen po zaškrtnutí při uložení (soubor pak čte jen vlastník). Obnovit vše připojení a nabídku disků ponechá.

## 0.2.0 – 2026-11-30

- Síť Windows (⇧F11, nabídka disků › Síť…): uložené sdílené složky SMB s heslem v Klíčence, připojení do /Volumes jako ve Finderu, položky v nabídce disků i v Upravit nabídku disků; F12 síťový svazek odpojí (používaný po dotazu násilím), při ukončení aplikace se připojené složky odpojí.
- Nabídka disků: za devátou položkou pokračují klávesy A, B, C… a názvy všech řádků jsou zarovnané pod sebou.
- Dialogy FTP/SFTP servery a Síť jdou celé ovládat z klávesnice: Tab (Shift+Tab obráceně) prochází seznam, tlačítka, přepínače, popup i zaškrtávátka, Enter stiskne tlačítko s fokusem.

## 0.1.0 – 2026-11-30

- První číslovaná verze: číslo verze a sestavení v okně O aplikaci a tato historie změn (O aplikaci › Historie změn).
- Nabídka disků označuje řádek pod myší.
- Dialog FTP/SFTP serverů: širší seznam, větší tlačítka +/−/duplikovat, bez prázdného místa vpravo; dlouhá adresa serveru se zkracuje uprostřed a celá je v tooltipu.

## Vývoj před zavedením verzí

### 2026-11-26

- F5/F6 s cílem „adresář/nové-jméno“ u jedné položky kopíruje či přesouvá pod novým jménem místo vytvoření adresáře.

### 2026-11-24

- Zabalit do ZIP (⌥F5): vlastní dialog ovladatelný z klávesnice místo systémového dialogu uložení, přesun do archivu, odeslání Enterem z polí hesla.
- Systémové dialogy (otevření, uložení) mají stejný jazyk jako aplikace.

### 2026-11-22

- Stručný režim: každý sloupec je široký podle nejdelšího jména v něm, jména se nezkracují.

### 2026-11-20

- Angličtina v aplikaci i na webu s volbou jazyka v Nastavení.
- O aplikaci: autor, kontakt e-mailem a tlačítko Nahlásit chybu na GitHubu.
- Web: přepínač motivu, sekce pro uživatele Salamanderu a časté otázky.

### 2026-11-19

- Webová stránka projektu (GitHub Pages); okno O aplikaci odkazuje na web a zdrojový kód.

### 2026-11-18

- Řádek adresáře ukazuje místo k dispozici včetně uvolnitelného a v závorce místo volné hned.

### 2026-11-17

- Ikona na nástrojové liště pro terminál na celé okno (⌘F12); ⌘F12 vrací fokus panelům.
- ⌃[ / ⌃] předávají fokus terminálu, ⌃↩ vkládá vždy celou cestu.
- Přetažení myší do podadresáře, i v témže panelu.

### 2026-11-16

- Terminál se přepne na celé okno po odeslání příkazu a po kliku na záložku; výběr myší se kopíruje do schránky.
- Vlastní dialog Oprávnění (⌃P) s právem spouštění, příkaz Duplikovat (⌘D) a podrobnější dialogy průběhu.

### 2026-11-14

- Vestavěný terminál (SwiftTerm) místo příkazové řádky, záložky terminálu (⌘T) a více hlavních oken (⌘N).
- Schránka souborů (⌘C / ⌘X / ⌘V) a přetahování mezi panely i z jiných aplikací podle zvyklostí macOS.
- Automatické obnovení panelu po změně adresáře zvenku.
- Zobrazit ve Finderu (⇧F3); Obsazené místo ukazuje postupně velikosti adresářů.
- Všechna hlášení a dotazy ve vlastním stylu aplikace; podrobnější okno O aplikaci.
- Pevné klávesy panelu a terminálu lze měnit v Nastavení › Klávesnice.

### 2026-11-13

- První verze: dvoupanelový správce souborů s jádrem v Rustu (lokální disk, ZIP/TAR/TAR.GZ, FTP, SFTP) a UI ve Swift/AppKit.
- Správa FTP/SFTP serverů a nabídka disků s vlastními adresáři, volným pořadím a zkratkami ⌘0–⌘9.
- Okno Vyhledat soubory a adresáře (⌃F) s hledáním v obsahu souborů a v archivech.
- Nastavení ve stylu Konfigurace Salamandera: klávesové zkratky, barevná schémata, uložení do souboru.
- Změnit atributy (⌘F2), Informace o jednotce (⌘F1), Vlastnosti (⌥↩), přejmenování přímo v panelu, mazání do koše (F8) i trvalé (⇧F8).
- Přetažení souborů z panelu do jiných aplikací a ikona aplikace.

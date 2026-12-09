// SPDX-FileCopyrightText: 2026 Open Samandarin Authors
// SPDX-License-Identifier: GPL-2.0-or-later

// Model jednoho panelu souborového manažeru ve stylu Salamandera:
// lokace (VFS + cesta), výpis s řádkem „..“, kurzor oddělený od označení,
// řazení podle sloupců, rychlé hledání a historie (zpět/vpřed, zanoření do archivu).

import AppKit

/// Lokace panelu: otevřený VFS + aktuální cesta v něm.
struct Location {
    let vfs: Vfs
    var path: String

    /// Je to stejné místo (tentýž otevřený VFS a stejná cesta)?
    func isSame(as other: Location) -> Bool {
        vfs === other.vfs && path == other.path
    }
}

/// Identifikátory sloupců tabulky (pořadí jako v Salamanderu).
enum ColumnID {
    static let name = "name"
    static let ext = "ext"
    static let type = "type"
    static let size = "size"
    static let date = "date"
    static let time = "time"
    static let attr = "attr"
}

/// Klíč řazení panelu (Ctrl+F3..F6 v Salamanderu).
enum SortKey {
    case name, ext, size, time
}

/// Jeden řádek panelu: položka výpisu nebo řádek „..“ (nadřazený adresář).
struct Row {
    let item: Item
    let isParent: Bool

    /// Jméno bez přípony (u adresářů celé jméno).
    var baseName: String {
        if isParent || item.isDir { return item.name }
        let parts = splitExtension(item.name)
        return parts.base
    }

    /// Přípona bez tečky (u adresářů prázdná).
    var ext: String {
        if isParent || item.isDir { return "" }
        return splitExtension(item.name).ext
    }
}

/// Rozdělí jméno souboru na základ a příponu (".bashrc" nemá příponu).
func splitExtension(_ name: String) -> (base: String, ext: String) {
    guard let dot = name.lastIndex(of: "."), dot != name.startIndex else {
        return (name, "")
    }
    let base = String(name[..<dot])
    let ext = String(name[name.index(after: dot)...])
    return (base, ext)
}

/// Rozhraní panelu → hlavní okno (překreslení stavových prvků, chyby).
protocol PanelDelegate: AnyObject {
    func panelDidReload(_ panel: PanelController)
    func panelStateChanged(_ panel: PanelController)
    func panelWantsActivation(_ panel: PanelController)
    func panel(_ panel: PanelController, failedWithPath path: String, error: Error)
}

/// Sledování změn adresáře na lokálním disku: zavolá `onChange`, když v něm
/// přibude, ubude nebo se přejmenuje položka (i z jiné aplikace), a také když
/// adresář sám zanikne (smazání, přejmenování, odpojení svazku). Sledování
/// končí zánikem objektu.
final class DirectoryWatcher {
    /// Cesta sledovaného adresáře.
    let path: String
    private let source: DispatchSourceFileSystemObject

    /// - Parameters:
    ///   - path: cesta adresáře na lokálním disku
    ///   - onChange: voláno na hlavním vlákně; parametr říká, zda adresář sám
    ///     zanikl – sledování pak už nic dalšího neohlásí
    init?(path: String, onChange: @escaping (_ directoryGone: Bool) -> Void) {
        // O_EVTONLY: jen pro oznámení změn, nebrání odpojení svazku.
        let descriptor = open(path, O_EVTONLY)
        guard descriptor >= 0 else { return nil }
        let gone: DispatchSource.FileSystemEvent = [.delete, .rename, .revoke]
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor,
                                                               eventMask: gone.union(.write), queue: .main)
        source.setEventHandler { [unowned source] in
            onChange(!source.data.isDisjoint(with: gone))
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        self.path = path
        self.source = source
    }

    deinit {
        source.cancel()
    }
}

/// Kontroler jednoho panelu (levý/pravý).
final class PanelController: NSObject {
    /// Aktuální lokace (VFS + cesta).
    private(set) var location: Location
    /// Lokace „pod“ archivem/FTP – návrat přes „..“ na kořeni.
    private(set) var parentLocations: [(location: Location, focus: String)] = []

    /// Záznam historie: lokace i se zanořením, ve kterém ležela (návrat do
    /// archivu či na server obnoví i cestu ven přes „..“).
    private struct HistoryEntry {
        let location: Location
        let parents: [(location: Location, focus: String)]
    }

    /// Historie pro Alt+←/Alt+→ (nejvýš `historyLimit` kroků zpět).
    private var backStack: [HistoryEntry] = []
    private var forwardStack: [HistoryEntry] = []
    private static let historyLimit = 100

    /// Výpis aktuálního adresáře (bez „..“).
    private(set) var items: [Item] = []
    /// Zobrazené řádky (setříděné, případně s „..“ na začátku).
    private(set) var rows: [Row] = []
    /// Počítadlo změn seznamu řádků (mřížka podle něj pozná, kdy znovu měřit jména).
    private(set) var rowsGeneration = 0
    /// Index řádku s kurzorem.
    private(set) var cursor: Int = 0
    /// Jména označených položek.
    private(set) var marked: Set<String> = []
    /// Spočítané velikosti adresářů (⌥F10) podle jména; platí do změny adresáře.
    private var dirSizes: [String: UInt64] = [:]
    /// Šifrování souborů archivů v aktuálním lokálním adresáři podle jména
    /// (zjišťuje se na pozadí po načtení výpisu, viz startEncryptionProbe).
    private var archiveEncryption: [String: EncryptionInfo] = [:]
    /// Pořadí zjišťování šifrování – použije se jen výsledek toho posledního.
    private var encryptionProbeGeneration = 0
    /// Zrušení běžícího zjišťování (nový výpis ho nahradí).
    private var encryptionProbeState: ProgressState?
    /// Nejvyšší počet archivů, jejichž šifrování se v jednom adresáři zjišťuje.
    private static let encryptionProbeLimit = 500
    /// Řazení.
    private(set) var sortKey: SortKey = .name
    private(set) var sortAscending = true
    /// Zobrazovat skryté soubory.
    var showHidden = SettingsSnapshot.defaults.showHiddenFiles {
        didSet { rebuildRows(keepFocus: true) }
    }
    /// Text rychlého hledání (nil = neaktivní).
    private(set) var quickSearch: String?
    /// Probíhá načítání výpisu.
    private(set) var isLoading = false

    /// Lokace, jejíž výpis je právě zobrazen (rozlišení obnovení vs. změny adresáře).
    private weak var loadedVfs: Vfs?
    private var loadedPath = ""
    /// Pořadí požadavků na načtení – použije se jen výsledek toho posledního.
    private var loadGeneration = 0
    /// Běží načítání výpisu (i tiché, které `isLoading` nenastavuje)?
    private var loadInFlight = false
    /// Sledování změn zobrazeného adresáře na lokálním disku.
    private var directoryWatcher: DirectoryWatcher?
    /// Načtení, které bylo poslední v okamžiku poslední změny adresáře zvenku;
    /// začalo-li od té doby novější, změnu už zahrnulo a tiché obnovení netřeba.
    private var externalChangeLoad = 0
    /// Je naplánované tiché obnovení po změně adresáře zvenku?
    private var silentReloadScheduled = false
    /// Jak dlouho trvalo poslední načtení a přestavění výpisu (podle toho se
    /// volí prodleva tichého obnovení – velký adresář se obnovuje méně často).
    private var lastLoadDuration: TimeInterval = 0

    /// Jméno, na které se má po načtení postavit kurzor (návrat z podadresáře).
    private var pendingFocus: String?
    /// Je panel aktivní (zdrojový)?
    var isActive = false

    weak var delegate: PanelDelegate?
    /// Pohled, který panel zobrazuje (tabulka) – nastavuje PanelView.
    weak var view: PanelView?

    init(location: Location) {
        self.location = location
        super.init()
    }

    // MARK: - Navigace

    /// Aktuální lokace jako záznam historie.
    private var currentEntry: HistoryEntry {
        HistoryEntry(location: location, parents: parentLocations)
    }

    /// Zapíše aktuální lokaci do historie před přechodem jinam (nový krok
    /// ruší historii vpřed; nejstarší kroky nad limit se zahazují).
    private func pushHistory() {
        backStack.append(currentEntry)
        if backStack.count > PanelController.historyLimit {
            backStack.removeFirst(backStack.count - PanelController.historyLimit)
        }
        forwardStack.removeAll()
    }

    /// Po zavření archivu nebo odpojení serveru vyřadí z historie kroky, které
    /// do zavřeného VFS vedou. Historie drží VFS naživu – bez toho by spojení
    /// se serverem zůstalo otevřené i po odpojení (F12).
    private func dropClosedFromHistory() {
        forwardStack.removeAll()
        let open = [location.vfs] + parentLocations.map(\.location.vfs)
        backStack.removeAll { entry in
            let used = [entry.location.vfs] + entry.parents.map(\.location.vfs)
            return !used.allSatisfy { vfs in open.contains { $0 === vfs } }
        }
    }

    /// Přejde na novou lokaci. Nový VFS (archiv, FTP) se zanoří:
    /// původní lokace se uloží a „..“ na kořeni se do ní vrátí.
    /// - Parameters:
    ///   - newLocation: cílová lokace
    ///   - nested: zanořit (původní lokace zůstane jako nadřazená)
    ///   - focus: jméno v původní lokaci, na které se kurzor postaví po návratu
    ///     ze zanoření (soubor archivu)
    ///   - select: jméno v nové lokaci, na které se kurzor postaví po načtení
    func navigate(_ newLocation: Location, nested: Bool = false, focus: String? = nil, select: String? = nil) {
        pushHistory()
        // Skok do jiného VFS bez zanoření ruší zanoření (archivy/FTP se zavřou).
        let leavesNested = !nested && newLocation.vfs !== location.vfs
        if nested {
            parentLocations.append((location, focus ?? ""))
        } else if leavesNested {
            parentLocations.removeAll()
        }
        location = newLocation
        if leavesNested {
            dropClosedFromHistory()
        }
        pendingFocus = select
        marked.removeAll()
        reload()
    }

    /// Přejde na položku uvnitř archivu na lokálním disku jedním krokem:
    /// panel se zanoří do archivu s kurzorem na položce a jako nadřazenou
    /// lokaci dostane adresář archivu – „..“ z kořene archivu tak vede zpět
    /// k jeho souboru. Dosavadní zanoření (jiný archiv, server) se zavře.
    /// - Parameters:
    ///   - archive: otevřený VFS archivu
    ///   - archivePath: cesta souboru archivu na disku
    ///   - path: cesta položky uvnitř archivu
    func showArchiveItem(_ archive: Vfs, archivePath: String, path: String) {
        pushHistory()
        parentLocations = [(Location(vfs: Vfs.localDisk, path: parentPath(archivePath)), lastComponent(archivePath))]
        location = Location(vfs: archive, path: parentPath(path))
        dropClosedFromHistory()
        pendingFocus = lastComponent(path)
        marked.removeAll()
        reload()
    }

    /// Jde do cesty ve stejném VFS.
    func changePath(_ path: String, focus: String? = nil) {
        pushHistory()
        location.path = path
        pendingFocus = focus
        marked.removeAll()
        reload()
    }

    /// Nadřazený adresář; na kořeni archivu/FTP se vrátí do původní lokace
    /// (archiv se tím zavře, server odpojí).
    func goUp() {
        if location.path != "/" {
            let focus = lastComponent(location.path)
            changePath(parentPath(location.path), focus: focus)
        } else if let previous = parentLocations.popLast() {
            leaveNested(to: previous)
        }
    }

    /// Zavře všechna zanořená VFS (archivy, FTP) a vrátí se na disk (F12).
    /// - Returns: false, pokud panel v žádném archivu ani na serveru není
    @discardableResult
    func closeNested() -> Bool {
        guard let base = parentLocations.first else { return false }
        parentLocations.removeAll()
        leaveNested(to: base)
        return true
    }

    /// Návrat ze zavíraného VFS do lokace, ze které se do něj vešlo
    /// (`parentLocations` už zavírané úrovně neobsahují).
    private func leaveNested(to parent: (location: Location, focus: String)) {
        location = parent.location
        pendingFocus = parent.focus
        marked.removeAll()
        dropClosedFromHistory()
        reload()
    }

    /// Převezme lokaci jiného panelu včetně zanoření (archiv, FTP/SFTP): oba
    /// panely pak sdílejí stejný VFS a „..“ na kořeni vede ven stejně jako v druhém
    /// panelu. Kurzor se postaví na položku, na které stojí druhý panel.
    func adoptLocation(of other: PanelController) {
        guard other !== self else { return }
        pushHistory()
        location = other.location
        parentLocations = other.parentLocations
        dropClosedFromHistory()
        pendingFocus = other.currentItem?.name
        marked.removeAll()
        reload()
    }

    /// Kořen aktuálního VFS (Ctrl+\).
    func goRoot() {
        guard location.path != "/" else { return }
        changePath("/")
    }

    /// Lze jít nahoru (zobrazuje se „..“)?
    var canGoUp: Bool {
        location.path != "/" || !parentLocations.isEmpty
    }

    /// Zpět v historii (Alt+←).
    func goBack() {
        guard let previous = backStack.popLast() else { return }
        forwardStack.append(currentEntry)
        restore(previous)
    }

    /// Vpřed v historii (Alt+→).
    func goForward() {
        guard let next = forwardStack.popLast() else { return }
        backStack.append(currentEntry)
        restore(next)
    }

    /// Přepnutí na krok historie (lokace i její zanoření; zásobníky historie
    /// upravuje volající).
    private func restore(_ entry: HistoryEntry) {
        location = entry.location
        parentLocations = entry.parents
        marked.removeAll()
        reload()
    }

    /// Přejde na cestu zadanou uživatelem (v aktuálním VFS; "~" = domov na lokálním disku).
    func goToTypedPath(_ typed: String) {
        let path = typed.trimmingCharacters(in: .whitespaces)
        guard !path.isEmpty else { return }
        changePath(resolveTypedPath(path, in: location))
    }

    /// Obnoví výpis na pozadí; kurzor a označení zůstanou na stejných jménech.
    func reload() {
        load(silent: false)
    }

    /// Načte výpis adresáře na pozadí.
    /// - Parameter silent: tiché obnovení po změně adresáře zvenku (viz
    ///   directoryChangedExternally): bez hlášení „Načítám…“, bez posunu výpisu
    ///   ke kurzoru a bez chybového hlášení, když adresář mezitím zmizel
    private func load(silent: Bool) {
        let vfs = location.vfs
        let path = location.path
        // Kurzor se drží na stejném jménu jen při obnovení téhož adresáře;
        // v jiném adresáři začíná na začátku (nebo na požadovaném jménu).
        let sameLocation = loadedVfs === vfs && loadedPath == path
        let focusName = pendingFocus ?? (sameLocation ? currentRow?.item.name : nil)
        loadGeneration += 1
        let generation = loadGeneration
        loadInFlight = true
        if !silent {
            isLoading = true
            delegate?.panelStateChanged(self)
        }
        let started = Date()
        // Tiché obnovení si nikdo nevyžádal – nemá soupeřit s prací uživatele.
        DispatchQueue.global(qos: silent ? .utility : .userInitiated).async { [weak self] in
            let result = Result { try vfs.list(path) }
            DispatchQueue.main.async {
                // Výsledek staršího načtení (mezitím začalo další – i po změně
                // lokace) se zahodí, jinak by mohl přepsat novější výpis i kurzor.
                guard let self, generation == self.loadGeneration else { return }
                self.loadInFlight = false
                self.isLoading = false
                defer { self.lastLoadDuration = Date().timeIntervalSince(started) }
                switch result {
                case .success(let listed) where silent && sameLocation && listed == self.items:
                    // Výpis se nezměnil (změnu už zahrnulo dřívější načtení, dočasný
                    // soubor vznikl a zase zmizel) – panel se nepřestavuje; jen se
                    // případně znovu naváže sledování (adresář vznikl znovu).
                    self.watchDirectory(vfs.realPath(path))
                case .success(let listed):
                    self.items = listed
                    // Označení necháme jen u jmen, která stále existují.
                    let names = Set(listed.map(\.name))
                    self.marked = self.marked.intersection(names)
                    // Spočítané velikosti adresářů zůstávají jen při obnovení téhož
                    // adresáře a jen u jmen, která stále existují.
                    self.dirSizes = sameLocation ? self.dirSizes.filter { names.contains($0.key) } : [:]
                    // Šifrování archivů z jiného adresáře neplatí; při obnovení téhož
                    // zůstává do nového zjištění (odznaky neblikají).
                    if !sameLocation { self.archiveEncryption = [:] }
                    // Tiché obnovení kurzor nevnucuje: uživatel jím během načítání
                    // mohl pohnout, platí jeho aktuální poloha.
                    if !silent { self.pendingFocus = focusName }
                    if !sameLocation {
                        self.cursor = 0
                        self.view?.directoryChanged()
                    }
                    self.loadedVfs = vfs
                    self.loadedPath = path
                    self.watchDirectory(vfs.realPath(path))
                    self.rebuildRows(keepFocus: true, scrollToCursor: !silent)
                    self.delegate?.panelDidReload(self)
                    self.startEncryptionProbe(listed, vfs: vfs, path: path)
                case .failure where silent:
                    // Adresář mezitím zmizel nebo nejde přečíst: výpis zůstane a chybu
                    // ohlásí až příští běžné načtení, které také znovu naváže sledování.
                    self.directoryWatcher = nil
                case .failure(let error):
                    self.items = []
                    self.loadedVfs = nil
                    self.rebuildRows(keepFocus: false)
                    self.delegate?.panelDidReload(self)
                    self.delegate?.panel(self, failedWithPath: path, error: error)
                }
            }
        }
    }

    // MARK: - Sledování změn adresáře

    /// Začne sledovat změny právě načteného adresáře (jen lokální disk; archiv
    /// a server cestu nemají). Tentýž adresář se sleduje dál beze změny.
    private func watchDirectory(_ path: String?) {
        guard path != directoryWatcher?.path else { return }
        directoryWatcher = path.flatMap { path in
            DirectoryWatcher(path: path) { [weak self] directoryGone in
                guard let self else { return }
                // Zaniklý adresář už změny nehlásí – příští načtení naváže sledování znovu.
                if directoryGone { self.directoryWatcher = nil }
                self.directoryChangedExternally()
            }
        }
    }

    /// Zobrazený adresář se změnil zvenku (jiná aplikace, terminál, druhý panel):
    /// panel se za chvíli sám tiše obnoví. Série změn se sloučí do jednoho obnovení.
    private func directoryChangedExternally() {
        externalChangeLoad = loadGeneration
        guard !silentReloadScheduled else { return }
        silentReloadScheduled = true
        // Prodleva sloučí sérii změn a omezí zátěž: aspoň půl vteřiny, u velkého
        // adresáře desetinásobek doby jeho načtení (nejvýš 5 s). Odložené volání
        // běží jen ve výchozím režimu smyčky událostí – během otevřené nabídky,
        // tažení myší nebo modálního dialogu obnovení počká.
        let delay = min(5, max(0.5, 10 * lastLoadDuration))
        perform(#selector(silentReloadDue), with: nil, afterDelay: delay)
    }

    /// Nastal čas tichého obnovení (viz directoryChangedExternally).
    @objc private func silentReloadDue() {
        silentReloadScheduled = false
        // Od poslední změny začalo novější načtení (vlastní operace, přechod jinam)
        // – změnu už zahrnulo.
        guard loadGeneration == externalChangeLoad else { return }
        if loadInFlight || !allowsSilentReload {
            // Běží načítání, které mohlo začít před změnou, nebo panel teď rušit
            // nelze – zkusit znovu později.
            directoryChangedExternally()
        } else {
            load(silent: true)
        }
    }

    /// Smí se panel právě teď sám tiše obnovit? Ne, když je nad oknem dialog
    /// (běžící operace obnoví panely sama), když se v panelu přejmenovává nebo
    /// když panel není vidět (terminál přes celé okno).
    private var allowsSilentReload: Bool {
        guard let view else { return true }
        return view.window?.attachedSheet == nil && !view.isRenaming && !view.isHiddenOrHasHiddenAncestor
    }

    // MARK: - Řádky a řazení

    /// Sestaví řádky z výpisu (filtr skrytých, řazení, „..“) a obnoví tabulku.
    /// - Parameters:
    ///   - keepFocus: kurzor zůstane na stejném jménu (jinak na začátku)
    ///   - scrollToCursor: posunout výpis tak, aby byl kurzor vidět
    private func rebuildRows(keepFocus: Bool, scrollToCursor: Bool = true) {
        let focusName = keepFocus ? (pendingFocus ?? currentRow?.item.name) : nil
        pendingFocus = nil

        let visible = showHidden ? items : items.filter { !$0.isHidden }
        let sorted = visible.sorted(by: compareItems)
        var newRows: [Row] = []
        if canGoUp {
            newRows.append(Row(item: Item(name: "..", size: 0, mtime: 0, flags: SAL_FLAG_DIR), isParent: true))
        }
        newRows += sorted.map { Row(item: $0, isParent: false) }
        rows = newRows
        rowsGeneration += 1

        // Kurzor na zapamatované jméno, jinak na začátek.
        if let focusName, let index = rowIndex(named: focusName) {
            cursor = index
        } else {
            cursor = min(cursor, max(rows.count - 1, 0))
            if !keepFocus { cursor = 0 }
        }
        view?.reloadTable()
        if scrollToCursor { view?.scrollCursorVisible() }
        delegate?.panelStateChanged(self)
    }

    /// Porovnání dvou položek podle aktuálního řazení (adresáře vždy první, podle jména).
    private func compareItems(_ lhs: Item, _ rhs: Item) -> Bool {
        if lhs.isDir != rhs.isDir {
            return lhs.isDir
        }
        let byName = lhs.name.localizedStandardCompare(rhs.name)
        // Adresáře řadíme vždy podle jména (jako Salamander), soubory podle klíče.
        if lhs.isDir {
            return sortAscending ? byName == .orderedAscending : byName == .orderedDescending
        }
        var result: ComparisonResult
        switch sortKey {
        case .name:
            result = byName
        case .ext:
            result = splitExtension(lhs.name).ext.localizedStandardCompare(splitExtension(rhs.name).ext)
            if result == .orderedSame { result = byName }
        case .size:
            result = lhs.size == rhs.size ? byName : (lhs.size < rhs.size ? .orderedAscending : .orderedDescending)
        case .time:
            result = lhs.mtime == rhs.mtime ? byName : (lhs.mtime < rhs.mtime ? .orderedAscending : .orderedDescending)
        }
        return sortAscending ? result == .orderedAscending : result == .orderedDescending
    }

    /// Uloží spočítanou velikost adresáře (⌥F10) a překreslí jeho řádek,
    /// takže se místo „DIR“ zobrazí velikost.
    /// - Parameters:
    ///   - bytes: součet velikostí souborů v adresáři (rekurzivně)
    ///   - name: jméno adresáře v aktuálním výpisu
    ///   - location: lokace, ve které se počítalo – po přechodu jinam se výsledek zahodí
    func setDirSize(_ bytes: UInt64, for name: String, in location: Location) {
        guard location.isSame(as: self.location) else { return }
        dirSizes[name] = bytes
        view?.fitSizeColumn()
        if let index = rowIndex(named: name) {
            view?.refreshRows([index])
            // Stavový řádek pod kurzorem ukazuje velikost také.
            if index == cursor { delegate?.panelStateChanged(self) }
        }
    }

    /// Šifrování položky pro odznak „C“: položka otevřeného archivu podle
    /// příznaků, soubor archivu na lokálním disku podle zjištění na pozadí.
    /// - Parameter item: položka výpisu
    /// - Returns: nil = bez odznaku (nešifrovaná položka v archivu, jiný soubor
    ///   než archiv, soubor mimo lokální disk nebo ještě nezjištěno)
    func encryptionInfo(for item: Item) -> EncryptionInfo? {
        EncryptionInfo(item: item, archiveKind: location.vfs.kind) ?? archiveEncryption[item.name]
    }

    /// Zjistí na pozadí šifrování souborů archivů v právě načteném adresáři
    /// (jen lokální disk, nejvýš `encryptionProbeLimit` archivů) a překreslí řádky,
    /// u nichž se výsledek změnil.
    /// - Parameters:
    ///   - listed: načtený výpis
    ///   - vfs: VFS výpisu
    ///   - path: cesta výpisu ve VFS
    private func startEncryptionProbe(_ listed: [Item], vfs: Vfs, path: String) {
        encryptionProbeGeneration += 1
        let generation = encryptionProbeGeneration
        // Předchozí dávka už nikoho nezajímá – zbylé archivy nečíst.
        encryptionProbeState?.cancel()
        let state = ProgressState()
        encryptionProbeState = state
        let candidates = Array(listed.lazy.filter { !$0.isDir && isProbedArchiveName($0.name) }.prefix(Self.encryptionProbeLimit))
        guard let directory = vfs.realPath(path), !candidates.isEmpty else {
            applyArchiveEncryption([:])
            return
        }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let results = ArchiveEncryptionCache.shared.lookup(candidates, in: directory, state: state)
            DispatchQueue.main.async {
                // Výsledek pro starší výpis nebo jiný adresář se zahodí.
                guard let self, generation == self.encryptionProbeGeneration,
                      self.loadedVfs === vfs, self.loadedPath == path else { return }
                self.applyArchiveEncryption(results)
            }
        }
    }

    /// Uloží zjištěné šifrování archivů a překreslí jen změněné řádky
    /// (a informační řádek, je-li změněná položka pod kurzorem).
    private func applyArchiveEncryption(_ results: [String: EncryptionInfo]) {
        let changed = Set(results.keys).union(archiveEncryption.keys).filter { results[$0] != archiveEncryption[$0] }
        guard !changed.isEmpty else { return }
        archiveEncryption = results
        view?.encryptionInfoChanged(changed.compactMap(rowIndex(named:)))
        if let name = currentRow?.item.name, changed.contains(name) {
            delegate?.panelStateChanged(self)
        }
    }

    /// Spočítaná velikost adresáře (⌥F10), nil = nespočítáno (zobrazí se „DIR“).
    /// - Parameter item: adresář z výpisu
    func dirSize(of item: Item) -> UInt64? {
        dirSizes[item.name]
    }

    /// Index řádku položky daného jména („..“ se nepočítá), nil = není ve výpisu.
    func rowIndex(named name: String) -> Int? {
        rows.firstIndex { !$0.isParent && $0.item.name == name }
    }

    /// Nastaví řazení; opakovaná volba stejného klíče obrací pořadí.
    func setSort(_ key: SortKey) {
        if sortKey == key {
            sortAscending.toggle()
        } else {
            sortKey = key
            sortAscending = true
        }
        rebuildRows(keepFocus: true)
        view?.updateSortIndicator()
    }

    // MARK: - Kurzor a označení

    /// Řádek pod kurzorem.
    var currentRow: Row? {
        cursor >= 0 && cursor < rows.count ? rows[cursor] : nil
    }

    /// Položka pod kurzorem (bez „..“).
    var currentItem: Item? {
        guard let row = currentRow, !row.isParent else { return nil }
        return row.item
    }

    /// Položky pro operaci: označené, jinak položka pod kurzorem (jako Salamander).
    var operationItems: [Item] {
        marked.isEmpty ? (currentItem.map { [$0] } ?? []) : markedItems
    }

    /// Označené položky (v pořadí řádků).
    var markedItems: [Item] {
        // Bez označení žádný průchod řádky (volá se při každém pohybu kurzoru).
        guard !marked.isEmpty else { return [] }
        return rows.filter { !$0.isParent && marked.contains($0.item.name) }.map(\.item)
    }

    /// Přesune kurzor (s omezením na rozsah) a překreslí dotčené řádky.
    func setCursor(_ index: Int) {
        guard !rows.isEmpty else { return }
        let clamped = max(0, min(index, rows.count - 1))
        let old = cursor
        cursor = clamped
        view?.refreshRows([old, clamped])
        view?.scrollCursorVisible()
        delegate?.panelStateChanged(self)
    }

    /// Je řádek označen?
    func isMarked(row: Int) -> Bool {
        guard row >= 0, row < rows.count, !rows[row].isParent else { return false }
        return marked.contains(rows[row].item.name)
    }

    /// Nastaví označení řádku („..“ označit nelze).
    func setMark(row: Int, _ on: Bool) {
        guard row >= 0, row < rows.count, !rows[row].isParent else { return }
        let name = rows[row].item.name
        if on { marked.insert(name) } else { marked.remove(name) }
        view?.refreshRows([row])
        delegate?.panelStateChanged(self)
    }

    /// Přepne označení řádku.
    func toggleMark(row: Int) {
        setMark(row: row, !isMarked(row: row))
    }

    /// Označí/odznačí rozsah řádků (Shift+klik).
    func setMarkRange(from: Int, to: Int, _ on: Bool) {
        let range = min(from, to)...max(from, to)
        for row in range where row >= 0 && row < rows.count && !rows[row].isParent {
            if on { marked.insert(rows[row].item.name) } else { marked.remove(rows[row].item.name) }
        }
        view?.reloadTable()
        delegate?.panelStateChanged(self)
    }

    /// Označí/odznačí položky odpovídající masce (Num +/-). Masku vyhodnocuje
    /// jádro – platí stejná pravidla jako při hledání; chybná maska hodí chybu.
    /// - Parameters:
    ///   - mask: skupina masek (`*.txt;*.md`, vyloučení za `|`)
    ///   - select: označit (jinak odznačit)
    ///   - includeDirs: použít masku i na adresáře
    func markByMask(_ mask: String, select: Bool, includeDirs: Bool) throws {
        let names = Array(markAllTargets(includeDirs: includeDirs))
        let matches = try coreMaskSelect(mask: mask, names: names)
        let matched = zip(names, matches).filter(\.1).map(\.0)
        if select { marked.formUnion(matched) } else { marked.subtract(matched) }
        markingChanged()
    }

    /// Označí všechny položky včetně adresářů / zruší všechna označení.
    func markAll(_ on: Bool) {
        if on {
            marked.formUnion(markAllTargets(includeDirs: true))
        } else {
            marked.removeAll()
        }
        markingChanged()
    }

    /// ⌘A: je-li už vše (adresáře jen s includeDirs) označené, zruší celé
    /// označení (vždy včetně adresářů), jinak vše označí (dříve označené zůstanou).
    func toggleMarkAll(includeDirs: Bool) {
        let targets = markAllTargets(includeDirs: includeDirs)
        if targets.isEmpty || !targets.isSubset(of: marked) {
            marked.formUnion(targets)
        } else {
            marked.removeAll()
        }
        markingChanged()
    }

    /// Po změně označení: překreslit panel a oznámit stav (informační řádek).
    private func markingChanged() {
        view?.reloadTable()
        delegate?.panelStateChanged(self)
    }

    /// Jména položek pro „označit vše“ (bez „..“, adresáře jen s includeDirs).
    private func markAllTargets(includeDirs: Bool) -> Set<String> {
        Set(rows.filter { !$0.isParent && (includeDirs || !$0.item.isDir) }.map(\.item.name))
    }

    /// Invertuje označení souborů (Num *); adresáře jen s includeDirs.
    func invertMarks(includeDirs: Bool) {
        marked.formSymmetricDifference(markAllTargets(includeDirs: includeDirs))
        markingChanged()
    }

    /// Nastaví označení přesně na zadaná jména (porovnání adresářů).
    func setMarked(_ names: Set<String>) {
        marked = names
        view?.reloadTable()
        delegate?.panelStateChanged(self)
    }

    /// Postaví kurzor na položku daného jména (pokud existuje).
    func focus(name: String) {
        if let index = rowIndex(named: name) {
            setCursor(index)
        } else {
            pendingFocus = name
        }
    }

    // MARK: - Rychlé hledání

    /// Přidá znak do rychlého hledání a skočí na první položku s prefixem.
    func quickSearchType(_ text: String) {
        let candidate = (quickSearch ?? "") + text
        if let index = findPrefix(candidate) {
            quickSearch = candidate
            setCursor(index)
        } else {
            // Žádná shoda: znak se nepřidá (pro první znak hledání ani nezačne).
            NSSound.beep()
        }
        delegate?.panelStateChanged(self)
    }

    /// Smaže poslední znak rychlého hledání.
    func quickSearchBackspace() {
        guard var text = quickSearch else { return }
        text.removeLast()
        quickSearch = text.isEmpty ? nil : text
        if let quickSearch, let index = findPrefix(quickSearch) {
            setCursor(index)
        }
        delegate?.panelStateChanged(self)
    }

    /// Ukončí rychlé hledání.
    func endQuickSearch() {
        guard quickSearch != nil else { return }
        quickSearch = nil
        delegate?.panelStateChanged(self)
    }

    /// Skok na další položku s prefixem rychlého hledání (šipka dolů během hledání).
    func quickSearchNext(forward: Bool) {
        guard let quickSearch, !rows.isEmpty else { return }
        let count = rows.count
        for offset in 1..<count {
            let index = (cursor + (forward ? offset : count - offset)) % count
            // Řádek „..“ se rychlým hledáním nehledá (stejně jako ve findPrefix).
            if !rows[index].isParent, rows[index].item.name.lowercased().hasPrefix(quickSearch.lowercased()) {
                setCursor(index)
                return
            }
        }
    }

    /// Index první položky (od kurzoru) se jménem začínajícím prefixem.
    private func findPrefix(_ prefix: String) -> Int? {
        let lower = prefix.lowercased()
        guard !rows.isEmpty else { return nil }
        // Nejprve od aktuálního řádku dál, pak od začátku (jako Salamander).
        let order = Array(cursor..<rows.count) + Array(0..<cursor)
        return order.first { !rows[$0].isParent && rows[$0].item.name.lowercased().hasPrefix(lower) }
    }

    // MARK: - Pomocné

    /// Reálná cesta na lokálním disku pro položku (nil u archivů a FTP).
    func localPath(of name: String) -> String? {
        location.vfs.realPath(joinPath(location.path, name))
    }

    /// Adresář panelu jako cesta na lokálním disku (nil v archivu a na FTP/SFTP).
    var localDirectory: String? {
        location.vfs.realPath(location.path)
    }

    /// Nejbližší adresář na lokálním disku: adresář panelu, v archivu či na
    /// FTP lokální adresář, ze kterého se vešlo; nil, když žádný není.
    var nearestLocalPath: String? {
        // realPath vrací cestu jen pro lokální VFS (jinak nil).
        let locations = [location] + parentLocations.reversed().map(\.location)
        return locations.lazy.compactMap { $0.vfs.realPath($0.path) }.first
    }

    /// Text řádku adresáře (VFS + cesta).
    var displayPath: String { displayPath(for: location.path) }

    /// Cesta uvnitř VFS panelu tak, jak ji ukazuje řádek adresáře (i pro jiný
    /// adresář téhož VFS, např. cíl kopie v progress dialogu).
    /// - Parameter path: cesta uvnitř VFS panelu
    func displayPath(for path: String) -> String {
        let vfs = location.vfs
        // Zanořený archiv na lokálním disku: cesta souboru archivu + cesta uvnitř.
        if let parent = parentLocations.last, parent.location.vfs.kind == SAL_VFS_LOCAL, vfs.isArchive {
            let archive = joinPath(parent.location.vfs.realPath(parent.location.path) ?? parent.location.path,
                                   parent.focus)
            return archive + (path == "/" ? "" : path)
        }
        return displayVfsPath(path, in: vfs)
    }
}

/// Cesta uvnitř VFS pro zobrazení: na lokálním disku skutečná cesta, jinak
/// „popisek  cesta“ (archiv, FTP/SFTP).
/// - Parameters:
///   - path: cesta uvnitř VFS
///   - vfs: souborový systém cesty
func displayVfsPath(_ path: String, in vfs: Vfs) -> String {
    if vfs.kind == SAL_VFS_LOCAL {
        return vfs.realPath(path) ?? path
    }
    return vfs.label + "  " + path
}

/// Cesta zadaná uživatelem (změna adresáře, cíl kopírování…) jako normalizovaná
/// cesta ve VFS: absolutní, nebo relativní k `location`; na lokálním disku se
/// rozvine „~“.
/// - Parameters:
///   - typed: zadaný text
///   - location: lokace, ke které se vztahují relativní cesty
func resolveTypedPath(_ typed: String, in location: Location) -> String {
    var path = typed
    if location.vfs.kind == SAL_VFS_LOCAL, path.hasPrefix("~") {
        path = (path as NSString).expandingTildeInPath
    }
    return normalizePath(path.hasPrefix("/") ? path : joinPath(location.path, path))
}

/// Normalizuje cestu (odstraní ".", "..", zdvojená lomítka).
func normalizePath(_ path: String) -> String {
    var parts: [Substring] = []
    for component in path.split(separator: "/") {
        if component == "." || component.isEmpty { continue }
        if component == ".." {
            if !parts.isEmpty { parts.removeLast() }
            continue
        }
        parts.append(component)
    }
    return "/" + parts.joined(separator: "/")
}

/// Naformátuje unixový čas na datum „d.M.yyyy“.
func formatDay(_ unixSeconds: Int64) -> String {
    guard unixSeconds > 0 else { return "" }
    return dayFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(unixSeconds)))
}

/// Naformátuje unixový čas na čas „H:mm:ss“.
func formatTime(_ unixSeconds: Int64) -> String {
    guard unixSeconds > 0 else { return "" }
    return timeFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(unixSeconds)))
}

// Formátovače sdílené (vytváření DateFormatteru je drahé).
private let dayFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "d.M.yyyy"
    return formatter
}()

private let timeFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "H:mm:ss"
    return formatter
}()

/// Velikost s mezerami po tisících (jako Salamander: „7 962“).
func formatExactSize(_ size: UInt64) -> String {
    groupedFormatter.string(from: NSNumber(value: size)) ?? "\(size)"
}

private let groupedFormatter: NumberFormatter = {
    let formatter = NumberFormatter()
    formatter.numberStyle = .decimal
    formatter.groupingSeparator = " "
    formatter.usesGroupingSeparator = true
    return formatter
}()

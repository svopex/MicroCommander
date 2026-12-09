// SPDX-FileCopyrightText: 2026 Open Samandarin Authors
// SPDX-License-Identifier: GPL-2.0-or-later

// Místa v nabídce disků (⌥F1/⌥F2) a na liště disků: systémové disky, vlastní
// adresáře uživatele, uložené FTP/SFTP servery a sdílené složky sítě Windows
// v jednom společném pořadí,
// s možností libovolnou položku skrýt. Dialog „Upravit nabídku disků…“.

import AppKit

/// Položka nabídky disků (disk, vlastní adresář, server nebo sdílená složka).
struct Place {
    enum Kind {
        case drive
        /// Vlastní adresář; path = uložená cesta (klíč místa), detail může být
        /// táž cesta zobrazená přes odkaz v domovském adresáři.
        case folder(path: String)
        case server(ServerProfile)
        /// Sdílená složka sítě Windows; mountPath = přípojný bod, je-li připojená.
        case network(NetworkShare, mountPath: String?)
    }

    /// Trvalý klíč pro pořadí a skrytí („drive:/cesta“, „folder:/cesta“,
    /// „server:UUID“, „network:UUID“).
    let key: String
    let kind: Kind
    let title: String
    /// Cesta (disk, adresář) nebo adresa serveru.
    let detail: String
    let icon: NSImage?

    /// Cesta na disku (nil u serveru a nepřipojené sdílené složky).
    var path: String? {
        switch kind {
        case .drive, .folder: return detail
        case .server: return nil
        case .network(_, let mountPath): return mountPath
        }
    }


    /// Je položka vlastní adresář?
    var isFolder: Bool {
        folderPath != nil
    }

    /// Uložená cesta vlastního adresáře (podle ní se adresář najde v úložišti);
    /// nil u ostatních položek.
    var folderPath: String? {
        if case .folder(let path) = kind { return path }
        return nil
    }

    /// Jde položku upravit (vlastní adresář, server, sdílená složka)? Disk ne –
    /// jeho název i cestu určuje systém.
    var isEditable: Bool {
        if case .drive = kind { return false }
        return true
    }

    // Klíče míst (jediné místo, kde se skládají prefixy).
    static func key(drive path: String) -> String { "drive:" + path }
    static func key(folder path: String) -> String { "folder:" + path }
    static func key(server id: UUID) -> String { "server:" + id.uuidString }
    static func key(network id: UUID) -> String { "network:" + id.uuidString }

    /// Popis typu položky pro dialog úprav.
    var kindName: String {
        switch kind {
        case .drive: return tr("Disk")
        case .folder: return tr("Adresář")
        case .server(let server): return server.isSftp ? "SFTP" : "FTP"
        case .network: return "SMB"
        }
    }
}

/// Vlastní adresář v nabídce disků.
struct CustomFolder: Codable, Equatable {
    var path: String
    /// Název v nabídce (výchozí = jméno adresáře).
    var title: String
}

/// Uložený stav nabídky disků (pořadí, skrytí, vlastní adresáře, zkratky)
/// pro soubor nastavení – stejné hodnoty jako v UserDefaults.
struct PlacesState: Equatable {
    /// Uložené pořadí klíčů míst (nil = výchozí pořadí, nic uloženo).
    var order: [String]?
    /// Klíče skrytých míst.
    var hidden: [String] = []
    /// Vlastní adresáře v pořadí přidání.
    var folders: [CustomFolder] = []
    /// Zkratky míst: klíč místa → číslice 0–9 (⌘0–⌘9).
    var shortcuts: [String: Int] = [:]

    /// Kopie jen se zkratkami, které jdou nastavit i v dialogu Upravit nabídku
    /// disků: číslice 0–9, každá u jediného místa (ručně upravený soubor).
    func sanitized() -> PlacesState {
        var copy = self
        var used = Set<Int>()
        copy.shortcuts = [:]
        // Abecední pořadí klíčů – při duplicitě vyhraje vždy stejné místo.
        for (key, digit) in shortcuts.sorted(by: { $0.key < $1.key }) where (0...9).contains(digit) {
            if used.insert(digit).inserted {
                copy.shortcuts[key] = digit
            }
        }
        return copy
    }
}

/// Pořadí, skrytí a vlastní adresáře nabídky disků (UserDefaults).
enum PlaceStore {
    /// Oznámení o změně (lišta disků se překreslí).
    static let changed = Notification.Name("MicroCommanderPlacesChanged")
    private static let orderKey = "placesOrder"
    private static let hiddenKey = "hiddenPlaces"
    private static let foldersKey = "customFolders"
    private static let shortcutsKey = "placeShortcuts"

    // MARK: Seznam míst

    /// Všechna místa v uloženém pořadí včetně skrytých.
    static func allPlaces() -> [Place] {
        ordered(naturalPlaces(), saved: savedOrder())
    }

    /// Místa zobrazená v nabídce (bez skrytých).
    static func visiblePlaces() -> [Place] {
        let hidden = hiddenKeys
        return allPlaces().filter { !hidden.contains($0.key) }
    }

    /// Seřadí místa podle uložených klíčů; místa, která v uloženém pořadí
    /// nejsou (nový svazek, nový server, nový adresář), přijdou na konec
    /// v přirozeném pořadí. Neexistující uložené klíče se přeskočí.
    static func ordered(_ natural: [Place], saved: [String]) -> [Place] {
        var byKey: [String: Place] = [:]
        for place in natural where byKey[place.key] == nil {
            byKey[place.key] = place
        }
        var result = saved.compactMap { byKey.removeValue(forKey: $0) }
        result += natural.filter { byKey.removeValue(forKey: $0.key) != nil }
        return result
    }

    /// Uložené pořadí klíčů; bez něj Domů a „/“ první.
    private static func savedOrder() -> [String] {
        UserDefaults.standard.stringArray(forKey: orderKey)
            ?? [NSHomeDirectory(), "/"].map(Place.key(drive:))
    }

    /// Místa v přirozeném pořadí: kořen, domov, svazky, vlastní adresáře,
    /// servery, sdílené složky sítě.
    private static func naturalPlaces() -> [Place] {
        func icon(_ path: String) -> NSImage {
            let image = NSWorkspace.shared.icon(forFile: path)
            image.size = NSSize(width: 16, height: 16)
            return image
        }
        var result = [
            Place(key: Place.key(drive: "/"), kind: .drive, title: "/", detail: "/", icon: icon("/")),
            Place(key: Place.key(drive: NSHomeDirectory()), kind: .drive, title: tr("Domů"), detail: NSHomeDirectory(),
                  icon: icon(NSHomeDirectory())),
        ]
        // Svazky kromě systémového (ten je už jako "/"). Připojená uložená
        // sdílená složka se jako disk neukazuje – je v nabídce jako síťová
        // položka, která si zapamatuje svůj přípojný bod.
        // Svazek, na jehož kořen vede odkaz z domovského adresáře (~/DataDisk →
        // /Volumes/DataDisk), se otevírá přes cestu odkazu, aby „..“ vedlo do
        // domovského adresáře. Klíč zůstává podle přípojného bodu (pořadí,
        // skrytí a zkratky se tím nemění). Domovský adresář se prochází líně –
        // jen když je připojený nějaký další svazek.
        lazy var aliases = volumeAliases(in: NSHomeDirectory())
        let shares = NetworkStore.load()
        var shareMounts: [UUID: String] = [:]
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeIsRootFileSystemKey, .volumeURLForRemountingKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        for url in urls {
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.volumeIsRootFileSystem == true { continue }
            if let remount = values?.volumeURLForRemounting,
               let share = shares.first(where: { $0.matches(remountURL: remount) }) {
                shareMounts[share.id] = url.path
                continue
            }
            result.append(Place(key: Place.key(drive: url.path), kind: .drive, title: values?.volumeName ?? url.lastPathComponent,
                                detail: aliasedPath(url.path, aliases: aliases), icon: icon(url.path)))
        }
        // Vlastní adresáře (i neexistující – ikona obecné složky jako v panelu).
        // Adresář na svazku s odkazem v domovském adresáři (uložený dřív jako
        // /Volumes/DataDisk/…) se zobrazí a otevře přes odkaz (~/DataDisk/…),
        // klíč zůstává podle uložené cesty.
        let folderIcon = NSWorkspace.shared.icon(for: .folder)
        folderIcon.size = NSSize(width: 16, height: 16)
        for folder in customFolders() {
            let exists = FileManager.default.fileExists(atPath: folder.path)
            let shown = exists && folder.path.hasPrefix(volumesPrefix) ? aliasedPath(folder.path, aliases: aliases) : folder.path
            result.append(Place(key: Place.key(folder: folder.path), kind: .folder(path: folder.path), title: folder.title,
                                detail: shown, icon: exists ? icon(folder.path) : folderIcon))
        }
        let serverIcon = NSImage(systemSymbolName: "server.rack", accessibilityDescription: nil)
        for server in ServerStore.load() {
            result.append(Place(key: Place.key(server: server.id), kind: .server(server), title: server.displayName,
                                detail: server.urlString, icon: serverIcon))
        }
        let shareIcon = NSImage(systemSymbolName: NetworkShare.symbolName, accessibilityDescription: nil)
        for share in shares {
            result.append(Place(key: Place.key(network: share.id), kind: .network(share, mountPath: shareMounts[share.id]),
                                title: share.displayName, detail: share.uncPath, icon: shareIcon))
        }
        return result
    }

    /// Symbolické odkazy v první úrovni adresáře (bez rekurze) podle cíle:
    /// fyzická cesta cíle → cesta odkazu. Při více odkazech na stejný cíl
    /// vyhrává abecedně první jméno.
    /// - Parameter directory: prohledávaný adresář (domovský adresář uživatele)
    /// - Returns: slovník cíl → odkaz; nečitelný adresář = prázdný slovník
    static func volumeAliases(in directory: String) -> [String: String] {
        let fileManager = FileManager.default
        guard let names = try? fileManager.contentsOfDirectory(atPath: directory) else { return [:] }
        var result: [String: String] = [:]
        for name in names.sorted() {
            let path = (directory as NSString).appendingPathComponent(name)
            // Jen symbolické odkazy; cíl se plně rozbalí (relativní odkazy, odkaz na odkaz).
            let url = URL(fileURLWithPath: path)
            guard (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true else { continue }
            let target = url.resolvingSymlinksInPath().path
            if result[target] == nil {
                result[target] = path
            }
        }
        return result
    }

    /// Adresář přípojných bodů svazků.
    private static let volumesPrefix = "/Volumes/"

    /// Cesta na svazku přepsaná přes symbolický odkaz z domovského adresáře:
    /// /Volumes/DataDisk/Zaloha při odkazu ~/DataDisk → /Volumes/DataDisk dá
    /// ~/DataDisk/Zaloha, takže „..“ v panelu vede do domovského adresáře.
    /// Berou se jen odkazy na adresáře v /Volumes (odkaz na „/“ nebo na
    /// systémový adresář by přepsal cokoli); při více vyhovujících vyhrává
    /// nejdelší cíl.
    /// - Parameters:
    ///   - path: absolutní cesta
    ///   - aliases: odkazy podle cíle (volumeAliases(in:))
    /// - Returns: cesta přes odkaz, nebo beze změny
    static func aliasedPath(_ path: String, aliases: [String: String]) -> String {
        guard path.hasPrefix(volumesPrefix) else { return path }
        var best: (target: String, link: String)?
        for (target, link) in aliases where target.hasPrefix(volumesPrefix) {
            // Cíl musí být celá cesta nebo její nadřazený adresář (ne jen začátek jména).
            guard path == target || path.hasPrefix(target + "/") else { continue }
            if target.count > best?.target.count ?? 0 {
                best = (target, link)
            }
        }
        guard let best else { return path }
        return best.link + path.dropFirst(best.target.count)
    }

    /// Cesta zadaná nebo vybraná uživatelem v podobě pro uložení: rozbalí „~“,
    /// odstraní koncové lomítko a „..“ a přepíše ji přes odkaz v domovském
    /// adresáři (aliasedPath). Nepoužívá normalizePath z panelu – ta „~“
    /// nerozbaluje a z prázdné cesty udělá „/“.
    /// - Parameters:
    ///   - path: cesta od uživatele
    ///   - aliases: odkazy domovského adresáře (nil = zjistí se teprve pro cestu v /Volumes)
    static func normalizedFolderPath(_ path: String, aliases: [String: String]? = nil) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespaces)
        let standardized = ((trimmed as NSString).expandingTildeInPath as NSString).standardizingPath
        guard standardized.hasPrefix(volumesPrefix) else { return standardized }
        return aliasedPath(standardized, aliases: aliases ?? volumeAliases(in: NSHomeDirectory()))
    }

    // MARK: Pořadí

    /// Uloží pořadí klíčů a oznámí změnu.
    private static func saveOrder(_ keys: [String]) {
        UserDefaults.standard.set(keys, forKey: orderKey)
        notify()
    }

    /// Prohodí dvě místa v celkovém pořadí (skrytá místa mezi nimi zůstanou).
    static func swap(_ first: String, _ second: String) {
        var keys = allPlaces().map(\.key)
        guard let a = keys.firstIndex(of: first), let b = keys.firstIndex(of: second) else { return }
        keys.swapAt(a, b)
        saveOrder(keys)
    }

    /// Přesune místo na první pozici.
    static func moveToFront(_ key: String) {
        move(key, before: allPlaces().first?.key)
    }

    /// Přesune místo před jiné místo (nil = na konec) – přetažení myší.
    static func move(_ key: String, before target: String?) {
        var keys = allPlaces().map(\.key)
        guard key != target, let index = keys.firstIndex(of: key) else { return }
        keys.remove(at: index)
        let insertAt = target.flatMap { keys.firstIndex(of: $0) } ?? keys.count
        keys.insert(key, at: insertAt)
        saveOrder(keys)
    }

    // MARK: Klávesové zkratky

    /// Zkratky míst: klíč místa → číslice 0–9 (⌘0–⌘9).
    static var shortcuts: [String: Int] {
        (UserDefaults.standard.dictionary(forKey: shortcutsKey) as? [String: Int]) ?? [:]
    }

    /// Nastaví (nil = zruší) zkratku místa; stejnou číslici ostatním místům odebere.
    /// Bez oznámení – lišta disků zkratky neukazuje, nabídka je čte při otevření.
    static func setShortcut(_ key: String, digit: Int?) {
        var map = shortcuts.filter { $0.key != key && $0.value != digit }
        if let digit { map[key] = digit }
        UserDefaults.standard.set(map, forKey: shortcutsKey)
    }

    /// Místo se zkratkou ⌘<číslice> (i skryté); nil = žádné.
    static func place(forShortcut digit: Int) -> Place? {
        guard let key = shortcuts.first(where: { $0.value == digit })?.key else { return nil }
        return allPlaces().first { $0.key == key }
    }

    /// Text zkratky pro zobrazení („⌘3“).
    static func shortcutLabel(_ digit: Int) -> String {
        "⌘\(digit)"
    }

    // MARK: Skrytí

    /// Klíče skrytých míst.
    static var hiddenKeys: Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: hiddenKey) ?? [])
    }

    /// Skryje nebo zobrazí místo.
    static func setHidden(_ key: String, _ hidden: Bool) {
        var keys = hiddenKeys
        if hidden { keys.insert(key) } else { keys.remove(key) }
        UserDefaults.standard.set(keys.sorted(), forKey: hiddenKey)
        notify()
    }

    // MARK: Vlastní adresáře

    /// Vlastní adresáře v pořadí přidání.
    private static func customFolders() -> [CustomFolder] {
        guard let data = UserDefaults.standard.data(forKey: foldersKey) else { return [] }
        return (try? JSONDecoder().decode([CustomFolder].self, from: data)) ?? []
    }

    private static func saveFolders(_ folders: [CustomFolder]) {
        guard let data = try? JSONEncoder().encode(folders) else { return }
        UserDefaults.standard.set(data, forKey: foldersKey)
        notify()
    }

    /// Přidá adresáře (už přidané se přeskočí); název = jméno adresáře.
    /// Cesty se ukládají přes odkaz v domovském adresáři (normalizedFolderPath) –
    /// výběr adresáře v systému vrací cestu přes /Volumes i po průchodu odkazem.
    /// - Returns: uložené cesty přidaných (i dříve přidaných) adresářů v pořadí vstupu
    @discardableResult
    static func addFolders(_ paths: [String]) -> [String] {
        var folders = customFolders()
        // Domovský adresář se projde jednou pro všechny vybrané cesty.
        let aliases = volumeAliases(in: NSHomeDirectory())
        let normalized = paths.map { normalizedFolderPath($0, aliases: aliases) }
        for path in normalized where !folders.contains(where: { $0.path == path }) {
            let name = (path as NSString).lastPathComponent
            folders.append(CustomFolder(path: path, title: name.isEmpty ? path : name))
        }
        saveFolders(folders)
        return normalized
    }

    /// Odebere vlastní adresář (i jeho příznak skrytí a zkratku ⌘0–⌘9, aby
    /// číslice nezůstala obsazená místem, které už neexistuje).
    static func removeFolder(path: String) {
        let key = Place.key(folder: path)
        if hiddenKeys.contains(key) {
            setHidden(key, false)
        }
        if shortcuts[key] != nil {
            setShortcut(key, digit: nil)
        }
        saveFolders(customFolders().filter { $0.path != path })
    }

    /// Přejmenuje vlastní adresář; prázdný název = jméno adresáře.
    static func renameFolder(path: String, title: String) {
        updateFolder(path: path, newPath: path, title: title)
    }

    /// Změní cestu a název vlastního adresáře. Při změně cesty se na novou cestu
    /// přenese i pořadí, skrytí a zkratka místa (klíč místa obsahuje cestu).
    /// - Parameters:
    ///   - path: dosavadní uložená cesta
    ///   - newPath: nová cesta (už normalizovaná – normalizedFolderPath)
    ///   - title: nový název; prázdný = jméno adresáře
    ///   Že novou cestu nemá jiný adresář, kontroluje volající (dialog úprav).
    static func updateFolder(path: String, newPath: String, title: String) {
        var folders = customFolders()
        guard let index = folders.firstIndex(where: { $0.path == path }) else { return }
        let trimmed = title.trimmingCharacters(in: .whitespaces)
        folders[index].path = newPath
        folders[index].title = trimmed.isEmpty ? (newPath as NSString).lastPathComponent : trimmed
        if newPath != path {
            renameKey(Place.key(folder: path), to: Place.key(folder: newPath))
        }
        saveFolders(folders)
    }

    /// Přejmenuje klíč místa v uloženém pořadí, skrytí a zkratkách (bez oznámení –
    /// oznámí ho následné uložení adresářů).
    private static func renameKey(_ oldKey: String, to newKey: String) {
        let defaults = UserDefaults.standard
        if let order = defaults.stringArray(forKey: orderKey) {
            defaults.set(order.map { $0 == oldKey ? newKey : $0 }, forKey: orderKey)
        }
        var hidden = hiddenKeys
        if hidden.remove(oldKey) != nil {
            hidden.insert(newKey)
            defaults.set(hidden.sorted(), forKey: hiddenKey)
        }
        if let digit = shortcuts[oldKey] {
            // setShortcut číslici starému klíči odebere a nic neoznamuje.
            setShortcut(newKey, digit: digit)
        }
    }

    // MARK: Soubor nastavení

    /// Celý uložený stav nabídky disků (Nastavení › Uložit do souboru…).
    static var savedState: PlacesState {
        PlacesState(order: UserDefaults.standard.stringArray(forKey: orderKey),
                    hidden: hiddenKeys.sorted(), folders: customFolders(), shortcuts: shortcuts)
    }

    /// Nahradí uložený stav nabídky disků (Načíst ze souboru… a OK) a oznámí změnu.
    /// - Parameter state: stav ze souboru; pořadí nil = výchozí pořadí
    static func restore(_ state: PlacesState) {
        let defaults = UserDefaults.standard
        if let order = state.order {
            defaults.set(order, forKey: orderKey)
        } else {
            defaults.removeObject(forKey: orderKey)
        }
        defaults.set(state.hidden.sorted(), forKey: hiddenKey)
        defaults.set(state.shortcuts, forKey: shortcutsKey)
        // saveFolders zapíše adresáře a zároveň oznámí změnu
        saveFolders(state.folders)
    }

    private static func notify() {
        NotificationCenter.default.post(name: changed, object: nil)
    }
}

/// Dialog „Upravit nabídku disků“: všechna místa v pořadí nabídky, zaškrtnutí =
/// zobrazit, přidání/odebrání a úprava vlastních adresářů (název, cesta), úprava
/// serverů a sdílených složek v jejich dialozích, posun nahoru/dolů.
/// Změny se ukládají hned.
final class PlacesWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    /// Hlavní okno – otevírá dialog serverů a sdílených složek (nil = jen snímek
    /// dialogu v self-testu, úprava serverů a složek pak nejde).
    private weak var mainController: MainWindowController?
    private let tableView = NSTableView()
    private let editButton = NSButton(title: tr("Upravit…"), target: nil, action: nil)
    private let removeButton = NSButton(title: tr("Odebrat"), target: nil, action: nil)
    private let upButton = NSButton()
    private let downButton = NSButton()
    private let noteLabel = NSTextField(wrappingLabelWithString: "")
    private var places: [Place] = []
    private var hidden: Set<String> = []
    private var shortcuts: [String: Int] = [:]

    /// Typ dat při přetahování řádku (index řádku jako text).
    private static let rowType = NSPasteboard.PasteboardType("com.github.svopex.microcommander.place-row")
    private static let showColumn = NSUserInterfaceItemIdentifier("show")
    private static let titleColumn = NSUserInterfaceItemIdentifier("title")
    private static let shortcutColumn = NSUserInterfaceItemIdentifier("shortcut")
    private static let detailColumn = NSUserInterfaceItemIdentifier("detail")

    /// Zobrazí dialog jako sheet nad hlavním oknem.
    static func show(parent: MainWindowController) {
        parent.presentSheet(PlacesWindowController(owner: parent))
    }

    /// - Parameter owner: hlavní okno, nad kterým dialog běží
    init(owner: MainWindowController? = nil) {
        self.mainController = owner
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 440),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.title = tr("Upravit nabídku disků")
        super.init(window: window)
        buildLayout()
        reload(selecting: 0)
        window.initialFirstResponder = tableView
    }

    required init?(coder: NSCoder) {
        fatalError(tr("Není podporováno"))
    }

    // MARK: Rozvržení

    /// Tabulka (Zobrazit / Název / Typ a cesta), pod ní tlačítka.
    private func buildLayout() {
        let columns: [(NSUserInterfaceItemIdentifier, String, CGFloat)] = [
            (PlacesWindowController.showColumn, trc("show", "Zobrazit"), 64),
            (PlacesWindowController.titleColumn, tr("Název"), 210),
            (PlacesWindowController.shortcutColumn, tr("Zkratka"), 86),
            (PlacesWindowController.detailColumn, tr("Typ a cesta / adresa"), 350),
        ]
        for (identifier, title, width) in columns {
            let column = NSTableColumn(identifier: identifier)
            column.title = title
            column.width = width
            tableView.addTableColumn(column)
        }
        tableView.rowHeight = 22
        tableView.style = .plain
        tableView.usesAlternatingRowBackgroundColors = true
        // Poslední sloupec vyplní zbytek šířky (nepřetéká mimo viditelnou oblast,
        // dlouhá cesta se zkrátí „…“ místo oříznutí okrajem).
        tableView.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        tableView.dataSource = self
        tableView.delegate = self
        // Dvojklik na řádek otevře úpravu položky (název vlastního adresáře se
        // dvojklikem přepisuje přímo v tabulce).
        tableView.target = self
        tableView.doubleAction = #selector(rowDoubleClicked(_:))
        // Přetahování řádků myší mění pořadí (vkládání mezi řádky).
        tableView.registerForDraggedTypes([PlacesWindowController.rowType])
        tableView.setDraggingSourceOperationMask(.move, forLocal: true)
        tableView.draggingDestinationFeedbackStyle = .gap
        let scroll = NSScrollView()
        scroll.documentView = tableView
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder

        let addButton = NSButton(title: tr("Přidat adresář…"), target: self, action: #selector(addClicked(_:)))
        editButton.target = self
        editButton.action = #selector(editClicked(_:))
        removeButton.target = self
        removeButton.action = #selector(removeClicked(_:))
        let arrows: [(NSButton, String, Selector, String)] = [
            (upButton, "chevron.up", #selector(upClicked(_:)), tr("Posunout nahoru")),
            (downButton, "chevron.down", #selector(downClicked(_:)), tr("Posunout dolů")),
        ]
        for (button, symbol, action, tip) in arrows {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)
            button.target = self
            button.action = action
            button.toolTip = tip
        }
        for button in [addButton, editButton, removeButton, upButton, downButton] {
            button.bezelStyle = .rounded
        }
        let closeButton = NSButton(title: tr("Zavřít"), target: self, action: #selector(closeClicked(_:)))
        closeButton.bezelStyle = .rounded
        closeButton.keyEquivalent = "\u{1b}"
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let buttons = NSStackView(views: [addButton, editButton, removeButton, upButton, downButton, spacer, closeButton])
        buttons.spacing = 8
        noteLabel.font = NSFont.systemFont(ofSize: 11)
        noteLabel.textColor = .secondaryLabelColor
        noteLabel.stringValue = tr("Odškrtnutá místa se v nabídce disků (⌥F1/⌥F2) a na liště disků nezobrazí. "
            + "Pořadí změníte přetažením myší nebo šipkami. Zkratka ⌘0–⌘9 otevře místo v aktivním panelu. "
            + "Adresář, server nebo sdílenou složku upravíte tlačítkem Upravit… nebo dvojklikem. "
            + "Adresář na disku s odkazem v domovském adresáři (~/DataDisk) se otevírá přes odkaz. "
            + "Servery se přidávají a odebírají ve správě FTP/SFTP serverů (F11), sdílené složky v dialogu Síť (⇧F11).")

        let content = NSView()
        for view in [scroll, noteLabel, buttons] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -18),
            noteLabel.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 8),
            noteLabel.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            noteLabel.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            buttons.topAnchor.constraint(equalTo: noteLabel.bottomAnchor, constant: 12),
            buttons.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            buttons.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            buttons.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            content.widthAnchor.constraint(equalToConstant: 780),
            content.heightAnchor.constraint(equalToConstant: 440),
        ])
        window?.contentView = content
    }

    /// Znovu načte místa a vybere místo podle klíče (nil = beze změny výběru).
    private func reload(selectingKey key: String?) {
        reload(selecting: nil)
        if let key, let row = places.firstIndex(where: { $0.key == key }) {
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            tableView.scrollRowToVisible(row)
        }
    }

    /// Znovu načte místa a skrytí z úložiště a vybere řádek.
    private func reload(selecting row: Int?) {
        places = PlaceStore.allPlaces()
        hidden = PlaceStore.hiddenKeys
        shortcuts = PlaceStore.shortcuts
        tableView.reloadData()
        if let row, !places.isEmpty {
            tableView.selectRowIndexes(IndexSet(integer: max(0, min(row, places.count - 1))), byExtendingSelection: false)
            tableView.scrollRowToVisible(tableView.selectedRow)
        }
        updateButtons()
    }

    /// Odebrat jde jen vlastní adresář, upravit vše kromě disků; posun podle pozice.
    private func updateButtons() {
        let row = tableView.selectedRow
        let valid = row >= 0 && row < places.count
        editButton.isEnabled = valid && places[row].isEditable
        removeButton.isEnabled = valid && places[row].isFolder
        upButton.isEnabled = valid && row > 0
        downButton.isEnabled = valid && row < places.count - 1
    }

    // MARK: Tabulka

    func numberOfRows(in tableView: NSTableView) -> Int {
        places.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let place = places[row]
        switch tableColumn?.identifier {
        case PlacesWindowController.showColumn?:
            // Zaškrtávátko zobrazení (tag = řádek).
            let checkbox = NSButton(checkboxWithTitle: "", target: self, action: #selector(visibilityToggled(_:)))
            checkbox.state = hidden.contains(place.key) ? .off : .on
            checkbox.tag = row
            return centered(checkbox)
        case PlacesWindowController.shortcutColumn?:
            // Nabídka zkratky: žádná nebo ⌘0–⌘9 (tag = řádek).
            let popup = NSPopUpButton(frame: .zero, pullsDown: false)
            popup.controlSize = .small
            popup.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
            popup.addItem(withTitle: "—")
            popup.addItems(withTitles: (0...9).map(PlaceStore.shortcutLabel))
            if let digit = shortcuts[place.key] {
                popup.selectItem(at: digit + 1)
            }
            popup.target = self
            popup.action = #selector(shortcutChanged(_:))
            popup.tag = row
            return centered(popup)
        case PlacesWindowController.titleColumn?:
            // Ikona + název; u vlastního adresáře upravitelný.
            let cell = NSTableCellView()
            let image = NSImageView(image: place.icon ?? NSImage())
            let field = NSTextField(string: place.title)
            field.isBordered = false
            field.drawsBackground = false
            field.lineBreakMode = .byTruncatingTail
            if place.isFolder {
                field.isEditable = true
                field.delegate = self
                field.tag = row
            } else {
                field.isEditable = false
                field.isSelectable = false
            }
            for view in [image, field] as [NSView] {
                view.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(view)
            }
            NSLayoutConstraint.activate([
                image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                image.widthAnchor.constraint(equalToConstant: 16),
                image.heightAnchor.constraint(equalToConstant: 16),
                field.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 6),
                field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                field.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            return cell
        default:
            // Typ položky a cesta / adresa (šedě).
            let text = NSMutableAttributedString(string: place.kindName + "   ",
                                                 attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium)])
            text.append(NSAttributedString(string: place.detail,
                                           attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]))
            // Vždy jeden řádek – dlouhá cesta se zkrátí uprostřed, nezalomí.
            let label = NSTextField(labelWithAttributedString: text.truncatingMiddle())
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            label.toolTip = place.detail
            return centered(label)
        }
    }

    /// Obal pohledu svisle vycentrovaný v buňce.
    private func centered(_ view: NSView) -> NSView {
        let cell = NSTableCellView()
        view.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
            view.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -4),
            view.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateButtons()
    }

    // MARK: Přetahování

    /// Zdroj přetažení: index řádku.
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        let item = NSPasteboardItem()
        item.setString(String(row), forType: PlacesWindowController.rowType)
        return item
    }

    /// Cíl přetažení: jen mezi řádky (ne na řádek), jen z této tabulky.
    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        guard info.draggingSource as? NSTableView === tableView else { return [] }
        if dropOperation == .on {
            tableView.setDropRow(row, dropOperation: .above)
        }
        return .move
    }

    /// Puštění: místo se přesune před řádek pod kurzorem (za poslední = na konec).
    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        guard let text = info.draggingPasteboard.string(forType: PlacesWindowController.rowType),
              let source = Int(text), source < places.count else { return false }
        let key = places[source].key
        PlaceStore.move(key, before: row < places.count ? places[row].key : nil)
        reload(selectingKey: key)
        return true
    }

    /// Dokončená úprava názvu vlastního adresáře.
    func controlTextDidEndEditing(_ obj: Notification) {
        // Bez změny názvu (Tab, ztráta fokusu) se nic neukládá.
        guard let field = obj.object as? NSTextField, field.tag < places.count,
              let path = places[field.tag].folderPath, field.stringValue != places[field.tag].title else { return }
        PlaceStore.renameFolder(path: path, title: field.stringValue)
        reload(selecting: field.tag)
    }

    // MARK: Akce

    @objc private func visibilityToggled(_ sender: NSButton) {
        guard sender.tag < places.count else { return }
        let key = places[sender.tag].key
        PlaceStore.setHidden(key, sender.state == .off)
        if sender.state == .off { hidden.insert(key) } else { hidden.remove(key) }
    }

    /// Změna zkratky; stejná zkratka se jinému místu odebere (překreslí se tabulka).
    @objc private func shortcutChanged(_ sender: NSPopUpButton) {
        guard sender.tag < places.count else { return }
        let index = sender.indexOfSelectedItem
        PlaceStore.setShortcut(places[sender.tag].key, digit: index > 0 ? index - 1 : nil)
        // Mění se jen sloupec zkratek (jinému místu mohla zkratka zmizet).
        shortcuts = PlaceStore.shortcuts
        if let column = tableView.tableColumns.firstIndex(where: { $0.identifier == PlacesWindowController.shortcutColumn }) {
            tableView.reloadData(forRowIndexes: IndexSet(integersIn: 0..<places.count), columnIndexes: IndexSet(integer: column))
        }
    }

    /// Výběr adresářů (i více najednou) a jejich přidání na konec nabídky.
    @objc private func addClicked(_ sender: Any?) {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.title = tr("Přidat adresáře do nabídky disků")
        panel.prompt = tr("Přidat")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let self else { return }
            let paths = PlaceStore.addFolders(panel.urls.map(\.path))
            // Výběr na první z přidaných adresářů.
            self.reload(selectingKey: paths.first.map(Place.key(folder:)))
        }
    }

    @objc private func removeClicked(_ sender: Any?) {
        let row = tableView.selectedRow
        guard row >= 0, row < places.count, let path = places[row].folderPath else { return }
        PlaceStore.removeFolder(path: path)
        reload(selecting: row)
    }

    /// Dvojklik na řádek: úprava položky. Na názvu vlastního adresáře ne – ten
    /// se dvojklikem přepisuje přímo v tabulce.
    @objc private func rowDoubleClicked(_ sender: Any?) {
        let row = tableView.clickedRow
        guard row >= 0, row < places.count else { return }
        let column = tableView.clickedColumn
        if places[row].isFolder, column >= 0, tableView.tableColumns[column].identifier == PlacesWindowController.titleColumn {
            return
        }
        edit(row: row)
    }

    @objc private func editClicked(_ sender: Any?) {
        edit(row: tableView.selectedRow)
    }

    /// Úprava položky: vlastní adresář ve vlastním dialogu nad tímto, server
    /// a sdílená složka v dialogu F11 / ⇧F11 s předvybranou položkou (tento
    /// dialog se zavře – ty dialogy samy připojují v hlavním okně). Disk nejde.
    private func edit(row: Int) {
        guard row >= 0, row < places.count else { return }
        switch places[row].kind {
        case .folder:
            editFolder(places[row])
        case .server(let server):
            closeAndShow { ConnectWindowController.show(parent: $0, selecting: server.id) }
        case .network(let share, _):
            closeAndShow { NetworkWindowController.show(parent: $0, selecting: share.id) }
        case .drive:
            NSSound.beep()
        }
    }

    /// Zavře tento dialog a otevře nad hlavním oknem jiný (sheet se zařadí
    /// za zavírání tohoto).
    private func closeAndShow(_ present: (MainWindowController) -> Void) {
        guard let mainController else {
            NSSound.beep()
            return
        }
        closeClicked(nil)
        present(mainController)
    }

    /// Dialog úpravy vlastního adresáře: název a cesta (s Procházet…). Cesta se
    /// uloží přes odkaz v domovském adresáři; jiný adresář se stejnou cestou
    /// dialog nezavře.
    /// - Parameter place: vlastní adresář v tabulce (uložená a zobrazená cesta, název)
    private func editFolder(_ place: Place) {
        guard let path = place.folderPath else { return }
        let pathView = FolderPathView(path: place.detail)
        let dialog = PromptDialog(title: tr("Upravit adresář"), message: tr("Název v nabídce disků:"), value: place.title,
                                  buttons: ["OK"], accessory: pathView)
        // Normalizovaná cesta z poslední kontroly – po potvrzení se uloží.
        var newPath = path
        dialog.shouldFinish = { [weak self] _ in
            newPath = PlaceStore.normalizedFolderPath(pathView.path)
            // Prázdná (nebo relativní) cesta či cesta jiného vlastního adresáře: dialog zůstane.
            // Porovnává se uložená i zobrazená cesta (starší adresář uložený přes /Volumes).
            let taken = self?.places.contains { other in
                guard let otherPath = other.folderPath, otherPath != path else { return false }
                return otherPath == newPath || other.detail == newPath
            } == true
            if !newPath.hasPrefix("/") || taken {
                NSSound.beep()
                pathView.focusPath()
                return false
            }
            return true
        }
        guard dialog.run(over: window) != nil else { return }
        PlaceStore.updateFolder(path: path, newPath: newPath, title: dialog.text)
        reload(selectingKey: Place.key(folder: newPath))
    }

    @objc private func upClicked(_ sender: Any?) {
        move(by: -1)
    }

    @objc private func downClicked(_ sender: Any?) {
        move(by: 1)
    }

    /// Posun vybraného místa o krok (výběr jde s ním).
    private func move(by delta: Int) {
        let row = tableView.selectedRow
        let target = row + delta
        guard row >= 0, target >= 0, target < places.count else { return }
        PlaceStore.swap(places[row].key, places[target].key)
        reload(selecting: target)
    }

    @objc private func closeClicked(_ sender: Any?) {
        window?.sheetParent?.endSheet(window!)
    }
}

/// Doplněk dialogu úpravy vlastního adresáře: popisek „Cesta:“, pole s cestou
/// a tlačítko Procházet… (výběr adresáře v systémovém dialogu).
private final class FolderPathView: NSView {
    private let pathField = NSTextField()
    private let browseButton = DialogButton(title: tr("Procházet…"), target: nil, action: nil)

    /// Cesta v poli (čte se po potvrzení dialogu).
    var path: String { pathField.stringValue }

    /// - Parameter path: výchozí cesta (zobrazená cesta adresáře)
    init(path: String) {
        // Šířku určí dialog při umístění, rozhoduje jen výška.
        super.init(frame: NSRect(x: 0, y: 0, width: 0, height: 52))
        pathField.stringValue = path
        pathField.makeSingleLineScrollable()
        browseButton.target = self
        browseButton.action = #selector(browseClicked(_:))
        let label = NSTextField(labelWithString: tr("Cesta:"))
        for view in [label, pathField, browseButton] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        browseButton.setContentHuggingPriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor),
            label.leadingAnchor.constraint(equalTo: leadingAnchor),
            pathField.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 6),
            pathField.leadingAnchor.constraint(equalTo: leadingAnchor),
            pathField.heightAnchor.constraint(equalToConstant: 24),
            browseButton.leadingAnchor.constraint(equalTo: pathField.trailingAnchor, constant: 8),
            browseButton.trailingAnchor.constraint(equalTo: trailingAnchor),
            browseButton.centerYAnchor.constraint(equalTo: pathField.centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError(tr("Není podporováno"))
    }

    // Souřadnice shora dolů – pořadí Tabu jde shora dolů jako v celém dialogu.
    override var isFlipped: Bool { true }

    /// Fokus do pole s cestou (po zamítnuté cestě).
    func focusPath() {
        window?.makeFirstResponder(pathField)
    }

    /// Procházet…: výběr adresáře, začíná se v adresáři z pole.
    @objc private func browseClicked(_ sender: Any?) {
        let current = (path as NSString).expandingTildeInPath
        let start = current.isEmpty ? nil : URL(fileURLWithPath: current, isDirectory: true)
        if let url = chooseDirectory(startingAt: start) {
            pathField.stringValue = PlaceStore.normalizedFolderPath(url.path)
        }
    }
}

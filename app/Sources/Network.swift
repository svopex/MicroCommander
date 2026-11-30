// SPDX-FileCopyrightText: 2026 Open Samandarin Authors
// SPDX-License-Identifier: GPL-2.0-or-later

// Síť Windows (SMB): uložené sdílené složky, jejich připojení systémovým
// frameworkem NetFS (stejně jako „Připojit k serveru“ ve Finderu – svazek se
// objeví v /Volumes a panel s ním pracuje jako s běžným diskem), odpojení
// a dialog Síť pro správu sdílených složek.

import AppKit
import NetFS

/// Způsob přihlášení ke sdílené složce.
enum NetworkAuth: Int, Codable {
    case password = 0, guest = 1
}

/// Uložená sdílená složka sítě Windows. Heslo se v profilu nikdy neukládá –
/// jen volitelně v Klíčence pod `id`.
struct NetworkShare: Codable, Equatable, SavedConnection {
    var id = UUID()
    /// Název v nabídce; prázdný = „složka na serveru“.
    var name = ""
    /// Jméno počítače (NetBIOS, DNS) nebo IP adresa.
    var host = ""
    /// Sdílená složka, volitelně s podadresářem („Temp“ nebo „Temp/Projekty“);
    /// prázdná = výběr složky systémovým dialogem při připojení.
    var share = ""
    /// Doména nebo pracovní skupina (volitelná).
    var domain = ""
    var user = ""
    var auth = NetworkAuth.password
    /// Ukládat heslo do Klíčenky.
    var savePassword = false

    /// Symbol SF Symbols pro sdílené složky (nabídka disků, lišta, panel nástrojů).
    static let symbolName = "externaldrive.connected.to.line.below"

    init() {}

    private enum CodingKeys: String, CodingKey {
        case id, name, host, share, domain, user, auth, savePassword
    }

    /// Dekódování odolné vůči chybějícím klíčům (pole přidaná v novější verzi
    /// dostanou výchozí hodnotu, uložené složky se neztratí).
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try values.decodeIfPresent(String.self, forKey: .name) ?? ""
        host = try values.decodeIfPresent(String.self, forKey: .host) ?? ""
        share = try values.decodeIfPresent(String.self, forKey: .share) ?? ""
        domain = try values.decodeIfPresent(String.self, forKey: .domain) ?? ""
        user = try values.decodeIfPresent(String.self, forKey: .user) ?? ""
        auth = try values.decodeIfPresent(NetworkAuth.self, forKey: .auth) ?? .password
        savePassword = try values.decodeIfPresent(Bool.self, forKey: .savePassword) ?? false
    }

    // Složky cesty sdílené složky (oddělovač „/“ i „\“ jako ve Windows).
    private var shareComponents: [String] {
        share.replacingOccurrences(of: "\\", with: "/").split(separator: "/").map(String.init)
    }

    /// Jméno sdílené složky (první část cesty).
    var shareName: String { shareComponents.first ?? "" }

    /// Podadresář uvnitř sdílené složky, který se otevře po připojení („“ = kořen).
    var subpath: String { shareComponents.dropFirst().joined(separator: "/") }

    /// Název pro nabídky a seznam složek.
    var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty { return trimmed }
        if host.isEmpty { return tr("Nová sdílená složka") }
        return shareName.isEmpty ? host : tr("%@ na %@", shareName, host)
    }

    /// Adresa ve tvaru UNC jako ve Windows („\\SERVER\složka\podadresář“).
    var uncPath: String {
        (["", "", host] + shareComponents).joined(separator: "\\")
    }

    /// Adresa s uživatelem pro seznam v dialogu.
    var detailWithUser: String {
        auth == .password && !user.isEmpty ? "\(uncPath)  (\(user))" : uncPath
    }

    /// URL pro NetFS: smb://[doména;]uživatel@server/složka. Uživatel je
    /// v URL (ne v parametru NetFS), aby šlo předat i doménu; znaky „@ : ; /“
    /// ve jméně (účet Microsoft je e-mail) se kódují.
    var mountURL: URL? {
        var components = URLComponents()
        components.scheme = "smb"
        components.host = host
        if auth == .password && !user.isEmpty {
            let allowed = CharacterSet.urlUserAllowed.subtracting(CharacterSet(charactersIn: "@:;/"))
            let encode = { (text: String) in text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text }
            let trimmedDomain = domain.trimmingCharacters(in: .whitespaces)
            components.percentEncodedUser = trimmedDomain.isEmpty ? encode(user) : encode(trimmedDomain) + ";" + encode(user)
        }
        // URLComponents.path mezery a další znaky ve jméně složky zakóduje sám.
        components.path = "/" + shareName
        return components.url
    }

    /// Patří připojený svazek (URL pro opětovné připojení) k této složce?
    /// Porovnává se server a jméno složky bez ohledu na velikost písmen
    /// (Windows je nerozlišuje); uživatel se nepočítá.
    func matches(remountURL url: URL) -> Bool {
        guard url.scheme?.lowercased() == "smb", let urlHost = url.host, !shareName.isEmpty,
              urlHost.caseInsensitiveCompare(host) == .orderedSame else { return false }
        let mountedShare = url.path.split(separator: "/").first.map(String.init) ?? ""
        return mountedShare.caseInsensitiveCompare(shareName) == .orderedSame
    }

    /// Přípojný bod, pokud je složka už připojená (i Finderem); jinak nil.
    /// Svazky se procházejí stejně jako v nabídce disků (bez skrytých).
    func mountedPath() -> String? {
        let keys: [URLResourceKey] = [.volumeURLForRemountingKey]
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return volumes.first { volume in
            (try? volume.resourceValues(forKeys: Set(keys)).volumeURLForRemounting).map { matches(remountURL: $0) } ?? false
        }?.path
    }

    /// Připojí složku (blokující – volat mimo hlavní vlákno). Už připojená
    /// složka se nepřipojuje znovu. Bez jména složky ukáže macOS dialog
    /// s výběrem sdílených složek serveru.
    /// - Parameter secret: heslo uživatele (u hosta se ignoruje)
    /// - Returns: přípojný bod a zda svazek připojilo právě toto volání
    func mount(secret: String) throws -> (path: String, mountedNow: Bool) {
        if let existing = mountedPath() { return (existing, false) }
        guard !host.isEmpty, let url = mountURL else { throw NetworkMountError.invalidAddress }
        // Volby relace (klíče z NetFS.h, v Swiftu nejsou makra CFSTR k dispozici):
        // bez systémových dialogů, kromě výběru složky, když jméno chybí.
        let openOptions = NSMutableDictionary()
        openOptions["UIOption"] = shareName.isEmpty ? "AllowUI" : "NoUI"
        if auth == .guest {
            openOptions["Guest"] = true
        }
        let password: CFString? = auth == .password ? secret as CFString : nil
        var mountpoints: Unmanaged<CFArray>?
        let status = NetFSMountURLSync(url as CFURL, nil, nil, password, openOptions, nil, &mountpoints)
        let paths = (mountpoints?.takeRetainedValue() as? [String]) ?? []
        if status == 0, let first = paths.first {
            return (first, true)
        }
        // Mezitím připojeno jinde (např. Finderem) – použije se existující svazek.
        if status == EEXIST, let existing = mountedPath() {
            return (existing, false)
        }
        throw NetworkMountError.status(status)
    }
}

/// Odpojování síťových svazků: svazky připojené aplikací v tomto běhu
/// a odpojení přímo voláním unmount(2) – bez systémového hlášení Finderu
/// („Disk nelze vysunout…“), chybu hlásí aplikace sama.
enum NetworkMounts {
    /// Přípojné body svazků, které připojila aplikace (jen hlavní vlákno).
    static var mountedByApp: Set<String> = []

    /// Odpojí svazek; obsazený svazek zkouší odpojit opakovaně (shell
    /// v terminálu přechází jinam s krátkou prodlevou, krátce ho drží i
    /// Spotlight nebo náhledy). Blokující.
    /// - Parameters:
    ///   - mountPoint: přípojný bod
    ///   - deadline: do kdy opakovat pokusy u obsazeného svazku
    /// - Returns: 0 = odpojeno, jinak errno (EBUSY = svazek se stále používá)
    static func unmountRetrying(_ mountPoint: String, until deadline: Date) -> Int32 {
        while true {
            if unmount(mountPoint, 0) == 0 { return 0 }
            let code = errno
            guard code == EBUSY, Date() < deadline else { return code }
            usleep(100_000)
        }
    }

    /// Při ukončení aplikace odpojí všechny svazky, které připojila. Shelly
    /// terminálů se nejdřív ukončí (končí s aplikací a svazek by blokovaly);
    /// co se ani po 2 s neuvolní (soubor otevřený v jiné aplikaci), odpojí se násilím.
    /// - Parameter controllers: hlavní okna aplikace
    static func unmountAllOnQuit(_ controllers: [MainWindowController]) {
        guard !mountedByApp.isEmpty else { return }
        controllers.forEach { $0.terminalPane.shutdown() }
        // Mezitím odpojený svazek vrátí hned EINVAL – předem se nefiltruje.
        let deadline = Date().addingTimeInterval(2)
        for path in mountedByApp where unmountRetrying(path, until: deadline) == EBUSY {
            unmount(path, MNT_FORCE)
        }
        mountedByApp.removeAll()
    }
}

/// Chyba připojení sdílené složky (kód NetFS: kladný = errno, záporný = OSStatus).
enum NetworkMountError: LocalizedError {
    case invalidAddress
    case status(Int32)

    /// Zrušeno uživatelem v systémovém dialogu (není to selhání).
    var isCancelled: Bool {
        if case .status(let code) = self { return code == -128 || code == ECANCELED }
        return false
    }

    var errorDescription: String? {
        switch self {
        case .invalidAddress:
            return tr("Neplatná adresa serveru.")
        case .status(let code):
            // Nejčastější chyby srozumitelně, ostatní systémovým textem s kódem.
            switch code {
            case EAUTH, EACCES, EPERM:
                return tr("Server odmítl přihlášení – zkontrolujte uživatele a heslo. "
                    + "U účtu Microsoft zadejte e-mail a heslo účtu (ne PIN Windows Hello).")
            case ENOENT:
                return tr("Sdílená složka na serveru neexistuje.")
            case -6004:
                return tr("Server nepovoluje přihlášení jako host.")
            case -6003, -5998:
                return tr("Server nemá žádné dostupné sdílené složky.")
            case let code where code > 0:
                return posixError(code).localizedDescription
            default:
                return tr("Připojení se nezdařilo (kód %@).", String(code))
            }
        }
    }
}

/// Seznam uložených sdílených složek v UserDefaults (JSON pod klíčem „networkShares“).
enum NetworkStore {
    private static let key = "networkShares"

    /// Načte uložené složky (bez uložených nebo při nečitelných datech prázdný seznam).
    static func load() -> [NetworkShare] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([NetworkShare].self, from: data)) ?? []
    }

    /// Uloží složky a oznámí změnu nabídce disků.
    static func save(_ shares: [NetworkShare]) {
        guard let data = try? JSONEncoder().encode(shares) else { return }
        UserDefaults.standard.set(data, forKey: key)
        NotificationCenter.default.post(name: PlaceStore.changed, object: nil)
    }
}

/// Rozbor adresy vložené do pole Server: „\\SERVER\složka\cesta“,
/// „//SERVER/složka“ nebo „smb://uživatel@SERVER/složka“.
/// - Parameter text: zadaný text
/// - Returns: server, složka (i s cestou) a uživatel z URL; nil = jen jméno serveru
func parseNetworkAddress(_ text: String) -> (host: String, share: String, user: String?)? {
    var rest = text.trimmingCharacters(in: .whitespaces)
    guard rest.contains("/") || rest.contains("\\") else { return nil }
    var user: String?
    // smb:// URL: uživatel je před posledním „@“ v části se serverem (jméno může být e-mail).
    if rest.lowercased().hasPrefix("smb://") {
        rest = String(rest.dropFirst(6))
        let authority = rest.prefix { $0 != "/" }
        if let at = authority.lastIndex(of: "@") {
            let rawUser = String(authority[..<at])
            user = (rawUser.removingPercentEncoding ?? rawUser).components(separatedBy: ":").first
            rest = String(rest[rest.index(after: at)...])
        }
        rest = rest.removingPercentEncoding ?? rest
    }
    let parts = rest.replacingOccurrences(of: "\\", with: "/").split(separator: "/").map(String.init)
    guard let host = parts.first else { return nil }
    return (host, parts.dropFirst().joined(separator: "/"), user)
}

extension MainWindowController {
    /// Připojí sdílenou složku na pozadí s dialogem průběhu a otevře ji v panelu.
    /// Bez zadaného hesla ho vezme z Klíčenky, chybějící si vyžádá dialogem
    /// (už připojená složka heslo nepotřebuje). Zrušit zavře dialog hned,
    /// připojování doběhne na pozadí.
    /// - Parameters:
    ///   - share: sdílená složka
    ///   - secret: heslo z formuláře dialogu („“ = Klíčenka nebo dotaz)
    ///   - panel: panel, ve kterém se složka otevře
    func connect(share: NetworkShare, secret: String = "", in panel: PanelController) {
        var secret = secret
        if share.auth == .password && secret.isEmpty && share.mountedPath() == nil {
            secret = share.savePassword ? (ServerKeychain.network.secret(for: share.id) ?? "") : ""
            if secret.isEmpty {
                guard let entered = askSecretText(title: tr("Heslo pro %@", share.user.isEmpty ? share.host : share.user),
                                                  text: tr("Sdílená složka %@ (%@).", share.displayName, share.uncPath),
                                                  okTitle: tr("Připojit")) else { return }
                secret = entered
            }
        }
        var mounted: (path: String, mountedNow: Bool)?
        beginProgress(title: tr("Připojuji %@…", share.displayName), dismissOnCancel: true, operation: { _ in
            mounted = try share.mount(secret: secret)
        }, completion: { [weak self] result in
            guard let self else { return }
            self.endProgress()
            switch result {
            case .success:
                guard let mounted else { return }
                // Svazek připojený aplikací se při jejím ukončení zase odpojí.
                if mounted.mountedNow {
                    NetworkMounts.mountedByApp.insert(mounted.path)
                }
                self.open(share: share, mountedAt: mounted.path, in: panel)
            case .failure(let error as NetworkMountError) where error.isCancelled:
                self.focusActivePanel()
            case .failure(let error):
                self.showConnectError(error, share: share, panel: panel)
            }
        })
    }

    /// Otevře připojenou složku v panelu (s podadresářem z nastavení).
    /// - Parameters:
    ///   - share: sdílená složka
    ///   - mountPoint: přípojný bod svazku
    ///   - panel: panel, ve kterém se složka otevře
    func open(share: NetworkShare, mountedAt mountPoint: String, in panel: PanelController) {
        openDrive(share.subpath.isEmpty ? mountPoint : joinPath(mountPoint, share.subpath), in: panel)
    }

    /// Chyba připojení s možností rovnou upravit nastavení složky.
    private func showConnectError(_ error: Error, share: NetworkShare, panel: PanelController) {
        let response = PromptDialog.show(title: tr("Připojení k %@ se nezdařilo", share.displayName),
                                         message: error.localizedDescription,
                                         buttons: ["OK", tr("Upravit sdílenou složku…")], over: window)
        if response == 1 {
            NetworkWindowController.show(parent: self, panel: panel, selecting: share.id)
        } else {
            focusActivePanel()
        }
    }

    /// Odpojí síťový svazek (SMB, AFP, NFS, WebDAV), na kterém je panel
    /// (Odpojit / F12 mimo archiv a FTP/SFTP). Panely a shelly terminálu na
    /// svazku (ve všech oknech) nejdřív přejdou do domovského adresáře, aby
    /// svazek nebyl obsazený; svazek, který se stále používá, jde po dotazu
    /// odpojit násilím. Mimo síťový svazek nedělá nic.
    func disconnectNetworkVolume(in panel: PanelController) {
        guard panel.location.vfs === Vfs.localDisk,
              let mountPoint = networkMountPoint(of: panel.location.path) else { return }
        // Každé okno musí svazek opustit (volání stojí před ||, aby se žádné nepřeskočilo).
        let movedShell = (AppDelegate.shared?.windowControllers ?? [self]).reduce(false) { $1.leaveVolume(mountPoint) || $0 }
        // Odpojení na pozadí: s přesunutým shellem se čeká, než provede „cd“;
        // jinak jen krátce (svazek drží jiná aplikace a čekání nepomůže).
        let deadline = Date().addingTimeInterval(movedShell ? 4 : 0.5)
        DispatchQueue.global(qos: .userInitiated).async {
            let code = NetworkMounts.unmountRetrying(mountPoint, until: deadline)
            DispatchQueue.main.async { [weak self] in
                self?.finishUnmount(mountPoint, code: code)
            }
        }
    }

    /// Panely a shelly terminálu tohoto okna, které jsou na svazku, přejdou
    /// do domovského adresáře.
    /// - Parameter mountPoint: přípojný bod odpojovaného svazku
    /// - Returns: byl na svazku některý shell terminálu
    func leaveVolume(_ mountPoint: String) -> Bool {
        let home = NSHomeDirectory()
        for panel in [leftPanel, rightPanel]
        where panel.location.vfs === Vfs.localDisk && isPath(panel.location.path, inside: mountPoint) {
            panel.changePath(home)
        }
        return terminalPane.leaveVolume(mountPoint, to: home)
    }

    /// Výsledek odpojení: obsazený svazek nabídne odpojit násilím, jinou chybu ohlásí.
    /// - Parameters:
    ///   - mountPoint: přípojný bod
    ///   - code: 0 = odpojeno, jinak errno
    private func finishUnmount(_ mountPoint: String, code: Int32) {
        switch code {
        case 0:
            NetworkMounts.mountedByApp.remove(mountPoint)
        case EBUSY:
            let response = PromptDialog.show(
                title: tr("Svazek %@ se stále používá", mountPoint),
                message: tr("Svazek má otevřený jiná aplikace nebo program v terminálu. Odpojit ho přesto? "
                    + "Neuložené změny v souborech otevřených ze svazku se mohou ztratit."),
                buttons: [tr("Odpojit přesto")], showsCancel: true, over: window)
            guard response == 0 else {
                focusActivePanel()
                return
            }
            if unmount(mountPoint, MNT_FORCE) == 0 {
                NetworkMounts.mountedByApp.remove(mountPoint)
            } else {
                showAlert(title: tr("Odpojení %@ se nezdařilo", mountPoint), text: posixError().localizedDescription)
            }
        default:
            showAlert(title: tr("Odpojení %@ se nezdařilo", mountPoint), text: posixError(code).localizedDescription)
        }
    }

    /// Přípojný bod síťového svazku, na kterém leží cesta (nil = lokální disk).
    private func networkMountPoint(of path: String) -> String? {
        var info = statfs()
        guard statfs(path, &info) == 0 else { return nil }
        guard ["smbfs", "afpfs", "nfs", "webdav"].contains(statfsString(info.f_fstypename)) else { return nil }
        return statfsString(info.f_mntonname)
    }
}

/// Dialog Síť: seznam uložených sdílených složek sítě Windows vlevo
/// (přidat +, odebrat −, duplikovat), formulář vybrané složky vpravo. Úpravy
/// se ukládají průběžně (přepnutí složky, Připojit, Zavřít); heslo jen na
/// přání, a to do Klíčenky.
final class NetworkWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private let nameField = NSTextField()
    private let hostField = NSTextField()
    private let shareField = NSTextField()
    // Popup, checkbox a tlačítka jsou KeyLoop*/DialogButton – dosažitelné Tabem.
    private let authPopup = KeyLoopPopUpButton(frame: .zero, pullsDown: false)
    private let domainField = NSTextField()
    private let userField = NSTextField()
    private let passField = NSSecureTextField()
    private let saveSecretCheckbox = KeyLoopButton(checkboxWithTitle: tr("Uložit heslo do Klíčenky"), target: nil, action: nil)
    private let noteLabel = NSTextField(wrappingLabelWithString: "")
    private let connectButton = DialogButton(title: tr("Připojit"), target: nil, action: nil)
    private let removeButton = DialogButton()
    private let duplicateButton = DialogButton()
    private let tableView = NSTableView()
    /// Řádky mřížky, které u přihlášení hosta nemají smysl.
    private var passwordOnlyRows: [NSGridRow] = []
    private weak var mainController: MainWindowController?
    /// Panel, ve kterém se složka otevře (nil = aktivní panel).
    private weak var targetPanel: PanelController?

    /// Uložené složky (pracovní kopie; ukládá se přes commitForm()).
    private var shares: [NetworkShare] = []
    /// Index složky, jejíž hodnoty jsou ve formuláři (nil = žádná).
    private var editingIndex: Int?
    /// Heslo z Klíčenky při načtení formuláře (zápis jen při změně).
    private var loadedSecret = ""
    /// Měla upravovaná složka uložené heslo (při vypnutí volby se smaže)?
    private var hadStoredSecret = false

    /// Zobrazí dialog jako sheet nad hlavním oknem.
    /// - Parameters:
    ///   - panel: panel, ve kterém se složka otevře (nil = aktivní)
    ///   - selecting: složka, která se má předvybrat (nil = první)
    static func show(parent: MainWindowController, panel: PanelController? = nil, selecting: UUID? = nil) {
        parent.presentSheet(NetworkWindowController(owner: parent, panel: panel, selecting: selecting))
    }

    init(owner: MainWindowController, panel: PanelController? = nil, selecting: UUID? = nil) {
        self.mainController = owner
        self.targetPanel = panel
        // DialogWindow: Enter stiskne tlačítko s fokusem, Escape dialog zavře.
        let window = DialogWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 380),
                                  styleMask: [.titled], backing: .buffered, defer: false)
        window.title = tr("Síť – sdílené složky Windows")
        super.init(window: window)
        window.onCancel = { [weak self] in self?.closeClicked(nil) }
        buildLayout()
        shares = NetworkStore.load()
        tableView.reloadData()
        if shares.isEmpty {
            loadForm(nil)
        } else {
            select(selecting.flatMap { id in shares.firstIndex { $0.id == id } } ?? 0)
        }
        // Fokus do seznamu (šipky vyberou složku, Enter připojí); u složky bez serveru do pole Server.
        window.initialFirstResponder = editingIndex != nil && hostField.stringValue.isEmpty ? hostField : tableView
    }

    required init?(coder: NSCoder) {
        fatalError(tr("Není podporováno"))
    }

    // MARK: - Rozvržení

    /// Seznam složek s tlačítky vlevo, mřížka popisek + pole vpravo, pod ní
    /// poznámka a tlačítka Zavřít / Připojit.
    private func buildLayout() {
        authPopup.addItems(withTitles: [tr("Uživatel a heslo"), tr("Host (bez hesla)")])
        authPopup.target = self
        authPopup.action = #selector(authChanged(_:))
        nameField.placeholderString = tr("složka na serveru")
        hostField.placeholderString = tr("POČÍTAČ, IP adresa nebo \\\\POČÍTAČ\\složka")
        shareField.placeholderString = tr("prázdné = vybrat při připojení")
        domainField.placeholderString = tr("volitelné, např. WORKGROUP")
        userField.placeholderString = tr("uživatel nebo e-mail účtu Microsoft")
        noteLabel.font = NSFont.systemFont(ofSize: 11)
        noteLabel.textColor = .secondaryLabelColor
        for field in [nameField, hostField, shareField, domainField, userField, passField] {
            field.usesSingleLineMode = true
            field.cell?.isScrollable = true
            field.delegate = self
        }

        let grid = NSGridView(views: [
            [NSTextField(labelWithString: tr("Název:")), nameField],
            [NSTextField(labelWithString: tr("Server:")), hostField],
            [NSTextField(labelWithString: tr("Sdílená složka:")), shareField],
            [NSTextField(labelWithString: tr("Přihlášení:")), authPopup],
            [NSTextField(labelWithString: tr("Doména:")), domainField],
            [NSTextField(labelWithString: tr("Uživatel:")), userField],
            [NSTextField(labelWithString: tr("Heslo:")), passField],
            [NSGridCell.emptyContentView, saveSecretCheckbox],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowSpacing = 8
        grid.columnSpacing = 8
        grid.rowAlignment = .firstBaseline
        passwordOnlyRows = [domainField, userField, passField, saveSecretCheckbox].map { grid.cell(for: $0)!.row! }
        hostField.widthAnchor.constraint(equalToConstant: 320).isActive = true

        // Seznam složek (jeden sloupec bez záhlaví), dvojklik = připojit.
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("share"))
        column.resizingMask = .autoresizingMask
        column.width = 200
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.rowHeight = 34
        tableView.style = .plain
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(connectClicked(_:))
        let scroll = NSScrollView()
        scroll.documentView = tableView
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder

        // Tlačítka pod seznamem (stejná jako v dialogu FTP/SFTP serverů).
        let listButtons = ConnectWindowController.listButtons(
            target: self, add: #selector(addClicked(_:)), remove: removeButton, removeAction: #selector(removeClicked(_:)),
            duplicate: duplicateButton, duplicateAction: #selector(duplicateClicked(_:)),
            toolTips: (tr("Přidat sdílenou složku"), tr("Odebrat vybranou sdílenou složku"),
                       tr("Duplikovat vybranou sdílenou složku (kopie se všemi nastaveními)")))

        let buttons = ConnectWindowController.dialogButtons(target: self, close: #selector(closeClicked(_:)),
                                                           connect: connectButton, connectAction: #selector(connectClicked(_:)))
        // Tab: seznam, tlačítka pod ním, pole formuláře shora dolů, Zavřít, Připojit.
        window?.setKeyViewLoop([tableView] + listButtons.arrangedSubviews + [
            nameField, hostField, shareField, authPopup, domainField, userField, passField, saveSecretCheckbox,
        ] + buttons.arrangedSubviews)

        let content = NSView()
        for view in [scroll, listButtons, grid, noteLabel, buttons] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        // Šířka mřížky se změří se všemi řádky, aby okno neměnilo šířku při skrývání.
        let gridWidth = ceil(grid.fittingSize.width)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18),
            scroll.widthAnchor.constraint(equalToConstant: 270),
            listButtons.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: -1),
            listButtons.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            listButtons.bottomAnchor.constraint(equalTo: buttons.bottomAnchor),
            grid.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            grid.leadingAnchor.constraint(equalTo: scroll.trailingAnchor, constant: 18),
            grid.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -18),
            grid.widthAnchor.constraint(equalToConstant: gridWidth),
            noteLabel.topAnchor.constraint(equalTo: grid.bottomAnchor, constant: 10),
            noteLabel.leadingAnchor.constraint(equalTo: grid.leadingAnchor),
            noteLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -18),
            buttons.topAnchor.constraint(greaterThanOrEqualTo: noteLabel.bottomAnchor, constant: 12),
            buttons.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -18),
            buttons.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            content.heightAnchor.constraint(greaterThanOrEqualToConstant: 380),
        ])
        window?.contentView = content
    }

    // MARK: - Seznam složek

    func numberOfRows(in tableView: NSTableView) -> Int {
        shares.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        // Upravovaná složka se kreslí z formuláře (název se mění při psaní).
        let share = row == editingIndex ? readForm(into: shares[row]) : shares[row]
        return ConnectWindowController.listCell(title: share.displayName, detail: share.detailWithUser)
    }

    /// Přepnutí složky: uložit rozpracovaný formulář a načíst vybranou složku.
    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = tableView.selectedRow
        guard row != editingIndex else { return }
        commitForm()
        loadForm(row >= 0 ? row : nil)
    }

    /// Vybere složku v seznamu; nezměněný výběr (po odebrání) načte formulář ručně.
    private func select(_ index: Int) {
        tableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        tableView.scrollRowToVisible(index)
        if editingIndex != index {
            commitForm()
            loadForm(index)
        }
    }

    /// Průběžná aktualizace řádku v seznamu při psaní.
    func controlTextDidChange(_ obj: Notification) {
        refreshEditingRow()
    }

    /// Adresa vložená celá do pole Server („\\POČÍTAČ\složka“, „smb://…“)
    /// se po opuštění pole rozdělí na server, složku a uživatele.
    func controlTextDidEndEditing(_ obj: Notification) {
        guard obj.object as? NSTextField === hostField,
              let parsed = parseNetworkAddress(hostField.stringValue) else { return }
        hostField.stringValue = parsed.host
        if !parsed.share.isEmpty {
            shareField.stringValue = parsed.share
        }
        if let user = parsed.user, !user.isEmpty {
            userField.stringValue = user
            authPopup.selectItem(at: NetworkAuth.password.rawValue)
            updateVisibility()
        }
        refreshEditingRow()
    }

    /// Překreslí řádek upravované složky podle formuláře.
    private func refreshEditingRow() {
        guard let index = editingIndex else { return }
        tableView.reloadData(forRowIndexes: IndexSet(integer: index), columnIndexes: IndexSet(integer: 0))
    }

    // MARK: - Formulář

    /// Naplní formulář hodnotami složky (heslo z Klíčenky, je-li uložené).
    private func loadForm(_ index: Int?) {
        editingIndex = index
        let share = index.map { shares[$0] } ?? NetworkShare()
        hadStoredSecret = share.savePassword
        nameField.stringValue = share.name
        hostField.stringValue = share.host
        shareField.stringValue = share.share
        authPopup.selectItem(at: share.auth.rawValue)
        domainField.stringValue = share.domain
        userField.stringValue = share.user
        saveSecretCheckbox.state = share.savePassword ? .on : .off
        loadedSecret = share.savePassword ? (ServerKeychain.network.secret(for: share.id) ?? "") : ""
        passField.stringValue = loadedSecret
        // Bez vybrané složky je formulář neaktivní.
        let enabled = index != nil
        for control in [nameField, hostField, shareField, authPopup, domainField, userField, passField,
                        saveSecretCheckbox, connectButton, removeButton, duplicateButton] as [NSControl] {
            control.isEnabled = enabled
        }
        updateVisibility()
    }

    /// Hodnoty formuláře přenesené do profilu (id zůstává).
    private func readForm(into share: NetworkShare) -> NetworkShare {
        var result = share
        let trimmed = { (field: NSTextField) in field.stringValue.trimmingCharacters(in: .whitespaces) }
        result.name = trimmed(nameField)
        result.host = trimmed(hostField)
        result.share = trimmed(shareField)
        result.auth = NetworkAuth(rawValue: authPopup.indexOfSelectedItem) ?? .password
        result.domain = trimmed(domainField)
        result.user = trimmed(userField)
        result.savePassword = saveSecretCheckbox.state == .on
        return result
    }

    /// Uloží formulář do vybrané složky (seznam do UserDefaults jen při změně);
    /// heslo zapíše do Klíčenky (jen při změně), bez volby „Uložit heslo“ ho smaže.
    private func commitForm() {
        guard let index = editingIndex else { return }
        let share = readForm(into: shares[index])
        if share != shares[index] {
            shares[index] = share
            NetworkStore.save(shares)
        }
        ServerKeychain.network.sync(passField.stringValue, save: share.savePassword && share.auth == .password,
                                    for: share.id, loaded: &loadedSecret, hadStored: &hadStoredSecret)
    }

    /// U hosta skryje doménu, uživatele a heslo; poznámka vysvětlí volbu.
    private func updateVisibility() {
        let guest = authPopup.indexOfSelectedItem == NetworkAuth.guest.rawValue
        passwordOnlyRows.forEach { $0.isHidden = guest }
        if editingIndex == nil {
            noteLabel.stringValue = shares.isEmpty
                ? tr("Seznam sdílených složek je prázdný – složku přidáte tlačítkem +.")
                : tr("Vyberte sdílenou složku v seznamu.")
        } else if guest {
            noteLabel.stringValue = tr("Přihlášení jako host musí server povolovat (Windows 10 a 11 ho mají ve výchozím stavu vypnuté).")
        } else {
            noteLabel.stringValue = tr("Složka se připojí jako ve Finderu (do /Volumes) a zůstane připojená, dokud ji neodpojíte (F12). "
                + "U účtu Microsoft zadejte e-mail a heslo účtu, ne PIN Windows Hello.")
        }
    }

    @objc private func authChanged(_ sender: Any?) {
        updateVisibility()
        refreshEditingRow()
    }

    // MARK: - Tlačítka

    /// Nová složka na konec seznamu.
    @objc private func addClicked(_ sender: Any?) {
        shares.append(NetworkShare())
        tableView.reloadData()
        select(shares.count - 1)
        NetworkStore.save(shares)
        window?.makeFirstResponder(hostField)
    }

    /// Kopie vybrané složky (nové id, název s „(kopie)“, i s uloženým heslem) hned za originál.
    @objc private func duplicateClicked(_ sender: Any?) {
        guard let index = editingIndex else { return }
        commitForm()
        let original = shares[index]
        var copy = original
        copy.id = UUID()
        copy.name = tr("%@ (kopie)", original.displayName)
        if original.savePassword {
            ServerKeychain.network.copySecret(from: original.id, to: copy.id)
        }
        shares.insert(copy, at: index + 1)
        NetworkStore.save(shares)
        tableView.reloadData()
        select(index + 1)
        window?.makeFirstResponder(nameField)
    }

    /// Odebrání vybrané složky po potvrzení (smaže i heslo v Klíčence).
    @objc private func removeClicked(_ sender: Any?) {
        guard let index = editingIndex, let window else { return }
        let share = shares[index]
        let response = PromptDialog.show(title: tr("Odebrat sdílenou složku „%@“?", share.displayName),
                                         message: tr("Složka zmizí ze seznamu i z nabídky disků; uložené heslo se smaže z Klíčenky."),
                                         buttons: [tr("Odebrat")], showsCancel: true, over: window)
        guard response == 0 else { return }
        ServerKeychain.network.removeSecret(for: share.id)
        shares.remove(at: index)
        NetworkStore.save(shares)
        // Upravovaná složka už neexistuje – nic se z formuláře neukládá.
        editingIndex = nil
        tableView.reloadData()
        if shares.isEmpty {
            loadForm(nil)
        } else {
            select(min(index, shares.count - 1))
        }
    }

    /// Zavření: rozpracované úpravy se uloží.
    @objc private func closeClicked(_ sender: Any?) {
        commitForm()
        window?.sheetParent?.endSheet(window!)
    }

    /// Připojení: dialog se zavře, průběh, chyby a chybějící heslo řeší hlavní okno.
    @objc private func connectClicked(_ sender: Any?) {
        guard let mainController, let index = editingIndex else { return }
        commitForm()
        let share = shares[index]
        guard !share.host.isEmpty else {
            window?.makeFirstResponder(hostField)
            NSSound.beep()
            return
        }
        let secret = share.auth == .password ? passField.stringValue : ""
        let panel = targetPanel ?? mainController.activePanel
        window?.sheetParent?.endSheet(window!)
        mainController.connect(share: share, secret: secret, in: panel)
    }
}

// SPDX-FileCopyrightText: 2026 Open Samandarin Authors
// SPDX-License-Identifier: GPL-2.0-or-later

// Dialogy: průběh operace se zrušením, správa a připojení FTP/SFTP serverů,
// interní prohlížeč (F3), volby šifrování při balení do ZIP, nabídka disků
// a dialog operací (cíl kopírování/přesunu, potvrzení mazání).

import AppKit

/// Progress dialog: nadpis operace (sheet titulek okna neukazuje), řádky
/// s podrobnostmi (odkud, kam), ukazatel průběhu, stav a tlačítko Zrušit.
final class ProgressDialog: NSWindowController {
    /// Stav pro C callback (cancel + čísla).
    let state = ProgressState()
    private let bar = NSProgressIndicator()
    private let label = NSTextField(labelWithString: tr("Zahajuji…"))
    private let parent: NSWindow?
    /// Jednotka hlášeného průběhu (bajty / položky) pro text pod ukazatelem.
    private let unit: ProgressUnit

    /// - Parameters:
    ///   - title: nadpis dialogu – co se děje a s čím („Kopírování 3 položek“)
    ///   - details: řádky s podrobnostmi pod nadpisem (Z: …, Do: …, V: …)
    ///   - unit: v čem operace hlásí průběh
    ///   - parentWindow: okno, nad kterým se dialog zobrazí jako sheet
    init(title: String, details: [String] = [], unit: ProgressUnit = .bytes, parentWindow: NSWindow?) {
        parent = parentWindow
        self.unit = unit
        let width: CGFloat = 460
        // Výška podle počtu řádků s podrobnostmi.
        let height = 126 + CGFloat(details.count) * 18
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.title = title
        super.init(window: window)

        // Rozvržení shora dolů: nadpis, podrobnosti, ukazatel, stav, Zrušit.
        let content = FlippedView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        let heading = NSTextField(labelWithString: title)
        heading.font = .boldSystemFont(ofSize: 13)
        heading.lineBreakMode = .byTruncatingMiddle
        content.place(heading, NSRect(x: 20, y: 16, width: width - 40, height: 18))
        var y: CGFloat = 38
        // Dlouhé cesty se zkracují uprostřed (začátek i jméno zůstanou vidět).
        for detail in details {
            let line = NSTextField(labelWithString: detail)
            line.font = .systemFont(ofSize: 11)
            line.textColor = .secondaryLabelColor
            line.lineBreakMode = .byTruncatingMiddle
            line.toolTip = detail
            content.place(line, NSRect(x: 20, y: y, width: width - 40, height: 15))
            y += 18
        }

        bar.isIndeterminate = true
        bar.startAnimation(nil)
        bar.minValue = 0
        bar.maxValue = 100
        content.place(bar, NSRect(x: 20, y: y + 6, width: width - 40, height: 18))
        label.lineBreakMode = .byTruncatingTail
        content.place(label, NSRect(x: 20, y: y + 32, width: width - 40, height: 17))
        let cancel = NSButton(title: tr("Zrušit"), target: self, action: #selector(cancelClicked(_:)))
        cancel.keyEquivalent = "\u{1b}"
        content.place(cancel, NSRect(x: width - 120, y: height - 42, width: 100, height: 28))
        window.contentView = content

        // Periodická aktualizace ukazatele (progress callback jen nastavuje stav).
        let timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        RunLoop.main.add(timer, forMode: .modalPanel)
        self.timer = timer
    }

    required init?(coder: NSCoder) {
        fatalError(tr("Není podporováno"))
    }

    private var timer: Timer?
    /// Volitelná akce po stisku Zrušit (beginProgress s dismissOnCancel dialog hned zavře).
    var onCancel: (() -> Void)?

    /// Zobrazí dialog jako sheet nad hlavním oknem.
    func begin() {
        if let parent {
            parent.beginSheet(self.window!)
        } else {
            showWindow(nil)
        }
    }

    /// Zavře dialog (sheet i okno).
    override func close() {
        timer?.invalidate()
        timer = nil
        // Sheet je nutné ukončit přes endSheet na rodiči (window.parent je u sheetu nil),
        // jinak rodičovské okno zůstane v modálním stavu a nepřijímá vstup.
        if let window, let sheetParent = window.sheetParent {
            sheetParent.endSheet(window)
        }
        window?.orderOut(nil)
    }

    /// Aktualizuje ukazatel podle stavu operace: se známým celkem procenta,
    /// jinak jen dosud zpracované množství (v bajtech nebo položkách).
    private func refresh() {
        let snapshot = state.snapshot()
        if snapshot.total > 0 {
            if bar.isIndeterminate {
                bar.stopAnimation(nil)
                bar.isIndeterminate = false
            }
            let percent = Double(snapshot.done) / Double(snapshot.total) * 100
            bar.doubleValue = percent
            switch unit {
            case .bytes:
                label.stringValue = tr("%@ z %@ (%@ %%)", formatSize(snapshot.done), formatSize(snapshot.total), String(Int(percent)))
            case .items:
                label.stringValue = tr("Položka %@ z %@", String(min(snapshot.done + 1, snapshot.total)), String(snapshot.total))
            }
        } else if snapshot.done > 0 {
            switch unit {
            case .bytes: label.stringValue = tr("Přeneseno %@", formatSize(snapshot.done))
            case .items: label.stringValue = tr("Zpracováno položek: %@", formatExactSize(snapshot.done))
            }
        }
    }

    @objc private func cancelClicked(_ sender: Any?) {
        state.cancel()
        onCancel?()
    }
}

/// Správa FTP/SFTP serverů: seznam uložených serverů vlevo (přidat +, odebrat −),
/// formulář vybraného serveru vpravo. Úpravy se ukládají průběžně (přepnutí
/// serveru, Připojit, Zavřít). U SFTP lze zvolit ověření: heslo, soubor se
/// soukromým klíčem (s volitelným heslem ke klíči) nebo ssh-agent. Hesla se
/// ukládají jen na přání, a to do Klíčenky.
final class ConnectWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private let nameField = NSTextField()
    // Tlačítka, popup a checkboxy jsou KeyLoop*/DialogButton – dosažitelné Tabem.
    private let kindFtp = KeyLoopButton(radioButtonWithTitle: "FTP", target: nil, action: nil)
    private let kindSftp = KeyLoopButton(radioButtonWithTitle: "SFTP", target: nil, action: nil)
    private let hostField = NSTextField()
    private let portField = NSTextField()
    private let userField = NSTextField()
    private let authPopup = KeyLoopPopUpButton(frame: .zero, pullsDown: false)
    private let passField = NSSecureTextField()
    private let keyField = NSTextField()
    private let keyButton = DialogButton(title: tr("Vybrat…"), target: nil, action: nil)
    private let passphraseField = NSSecureTextField()
    private let saveSecretCheckbox = KeyLoopButton(checkboxWithTitle: tr("Uložit heslo do Klíčenky"), target: nil, action: nil)
    private let noteLabel = NSTextField(wrappingLabelWithString: "")
    private let connectButton = DialogButton(title: tr("Připojit"), target: nil, action: nil)
    private let removeButton = DialogButton()
    private let duplicateButton = DialogButton()
    private let tableView = NSTableView()
    private var grid: NSGridView!
    /// Řádky mřížky skrývané podle protokolu a ověření.
    private var authRow: NSGridRow!
    private var passwordRow: NSGridRow!
    private var keyRow: NSGridRow!
    private var passphraseRow: NSGridRow!
    private var saveSecretRow: NSGridRow!
    private weak var mainController: MainWindowController?
    /// Panel, ve kterém se server otevře (nil = aktivní panel).
    private weak var targetPanel: PanelController?

    /// Uložené servery (pracovní kopie; ukládá se přes persist()).
    private var servers: [ServerProfile] = []
    /// Index serveru, jehož hodnoty jsou ve formuláři (nil = žádný).
    private var editingIndex: Int?
    /// Heslo z Klíčenky při načtení formuláře (zápis jen při změně).
    private var loadedSecret = ""
    /// Měl upravovaný server uložené heslo (při vypnutí volby se smaže)?
    private var hadStoredSecret = false

    /// Zobrazí správu serverů jako sheet nad hlavním oknem.
    /// - Parameters:
    ///   - panel: panel, ve kterém se server otevře (nil = aktivní)
    ///   - selecting: server, který se má předvybrat (nil = první)
    static func show(parent: MainWindowController, panel: PanelController? = nil, selecting: UUID? = nil) {
        // Kontroler musí žít po celou dobu sheetu (jinak tlačítka nereagují).
        let controller = ConnectWindowController(owner: parent, panel: panel, selecting: selecting)
        parent.presentSheet(controller)
    }

    init(owner: MainWindowController, panel: PanelController? = nil, selecting: UUID? = nil) {
        self.mainController = owner
        self.targetPanel = panel
        // DialogWindow: Enter stiskne tlačítko s fokusem, Escape dialog zavře.
        let window = DialogWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 380),
                                  styleMask: [.titled], backing: .buffered, defer: false)
        window.title = tr("FTP/SFTP servery")
        super.init(window: window)
        window.onCancel = { [weak self] in self?.closeClicked(nil) }
        buildLayout()
        servers = ServerStore.load()
        tableView.reloadData()
        let initial = selecting.flatMap { id in servers.firstIndex { $0.id == id } } ?? 0
        if servers.isEmpty {
            loadForm(nil)
        } else {
            select(initial)
        }
        // Fokus do seznamu (šipky vyberou server, Enter připojí); u serveru bez adresy do pole Server.
        window.initialFirstResponder = editingIndex != nil && hostField.stringValue.isEmpty ? hostField : tableView
    }

    required init?(coder: NSCoder) {
        fatalError(tr("Není podporováno"))
    }

    // MARK: - Rozvržení

    /// Seznam serverů s tlačítky +/− vlevo, mřížka popisek + pole vpravo;
    /// řádky pro heslo/klíč se skrývají podle volby ověření.
    private func buildLayout() {
        for button in [kindFtp, kindSftp] {
            button.target = self
            button.action = #selector(kindChanged(_:))
        }
        authPopup.addItems(withTitles: [tr("Heslo"), tr("Soubor s klíčem"), tr("Klíče ze ssh-agenta")])
        authPopup.target = self
        authPopup.action = #selector(authChanged(_:))
        keyButton.target = self
        keyButton.action = #selector(chooseKey(_:))
        keyButton.bezelStyle = .rounded
        nameField.placeholderString = tr("uživatel@server")
        keyField.placeholderString = "~/.ssh/id_ed25519"
        keyField.lineBreakMode = .byTruncatingHead
        passphraseField.placeholderString = tr("jen u klíče chráněného heslem")
        noteLabel.font = NSFont.systemFont(ofSize: 11)
        noteLabel.textColor = .secondaryLabelColor
        for field in [nameField, hostField, portField, userField, passField, keyField, passphraseField] {
            field.usesSingleLineMode = true
            field.cell?.isScrollable = true
        }
        // Název v seznamu se mění průběžně s poli název/server/uživatel.
        for field in [nameField, hostField, userField] {
            field.delegate = self
        }

        let kindRow = NSStackView(views: [kindFtp, kindSftp])
        kindRow.spacing = 16
        let keyStack = NSStackView(views: [keyField, keyButton])
        keyStack.spacing = 6
        keyField.widthAnchor.constraint(greaterThanOrEqualToConstant: 200).isActive = true
        grid = NSGridView(views: [
            [NSTextField(labelWithString: tr("Název:")), nameField],
            [NSTextField(labelWithString: tr("Protokol:")), kindRow],
            [NSTextField(labelWithString: tr("Server:")), hostField],
            [NSTextField(labelWithString: tr("Port:")), portField],
            [NSTextField(labelWithString: tr("Uživatel:")), userField],
            [NSTextField(labelWithString: tr("Ověření:")), authPopup],
            [NSTextField(labelWithString: tr("Heslo:")), passField],
            [NSTextField(labelWithString: tr("Soubor s klíčem:")), keyStack],
            [NSTextField(labelWithString: tr("Heslo ke klíči:")), passphraseField],
            [NSGridCell.emptyContentView, saveSecretCheckbox],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowSpacing = 8
        grid.columnSpacing = 8
        grid.rowAlignment = .firstBaseline
        // Řádek mřížky podle pole v něm (nezávisí na pořadí řádků).
        func row(of view: NSView) -> NSGridRow { grid.cell(for: view)!.row! }
        authRow = row(of: authPopup)
        passwordRow = row(of: passField)
        keyRow = row(of: keyStack)
        passphraseRow = row(of: passphraseField)
        saveSecretRow = row(of: saveSecretCheckbox)
        hostField.widthAnchor.constraint(equalToConstant: 300).isActive = true
        portField.widthAnchor.constraint(equalToConstant: 70).isActive = true

        // Seznam serverů (jeden sloupec bez záhlaví), dvojklik = připojit.
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("server"))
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
        // Sloupec se přizpůsobí šířce viditelné oblasti, aby text nezasahoval pod posuvník.
        column.resizingMask = .autoresizingMask
        column.width = 200

        let listButtons = ConnectWindowController.listButtons(
            target: self, add: #selector(addClicked(_:)), remove: removeButton, removeAction: #selector(removeClicked(_:)),
            duplicate: duplicateButton, duplicateAction: #selector(duplicateClicked(_:)),
            toolTips: (tr("Přidat server"), tr("Odebrat vybraný server"),
                       tr("Duplikovat vybraný server (kopie se všemi nastaveními)")))

        let buttons = ConnectWindowController.dialogButtons(target: self, close: #selector(closeClicked(_:)),
                                                           connect: connectButton, connectAction: #selector(connectClicked(_:)))
        // Tab: seznam, tlačítka pod ním, pole formuláře shora dolů, Zavřít, Připojit.
        window?.setKeyViewLoop([tableView] + listButtons.arrangedSubviews + [
            nameField, kindFtp, kindSftp, hostField, portField, userField, authPopup, passField,
            keyField, keyButton, passphraseField, saveSecretCheckbox,
        ] + buttons.arrangedSubviews)

        let content = NSView()
        for view in [scroll, listButtons, grid!, noteLabel, buttons] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        // Šířka dialogu plyne z obsahu (seznam + mřížka + okraje), bez prázdného
        // místa vpravo. Šířka mřížky se změří teď, kdy jsou vidět všechny řádky
        // (i nejširší řádek klíče), aby okno neměnilo šířku při skrývání řádků.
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

    // MARK: - Seznam serverů

    func numberOfRows(in tableView: NSTableView) -> Int {
        servers.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        // Upravovaný server se kreslí z formuláře (název se mění při psaní).
        let server = row == editingIndex ? readForm(into: servers[row]) : servers[row]
        return ConnectWindowController.listCell(title: server.displayName, detail: server.urlString)
    }

    /// Řádek seznamu uložených připojení (sdílí i dialog Síť): název tučně,
    /// pod ním adresa šedě. Každý řádek je samostatný jednořádkový popisek,
    /// aby se dlouhá adresa nezalomila do třetího řádku mimo buňku, ale
    /// zkrátila se (celá je v tooltipu).
    /// - Parameters:
    ///   - title: název připojení
    ///   - detail: adresa připojení
    static func listCell(title: String, detail: String) -> NSView {
        let nameLabel = NSTextField(labelWithString: title)
        nameLabel.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        nameLabel.lineBreakMode = .byTruncatingTail
        // Adresa se zkracuje uprostřed – začátek (protokol, uživatel) i konec (port) zůstanou vidět.
        let urlLabel = NSTextField(labelWithString: detail)
        urlLabel.font = NSFont.systemFont(ofSize: 11)
        urlLabel.textColor = .secondaryLabelColor
        urlLabel.lineBreakMode = .byTruncatingMiddle
        let lines = NSStackView(views: [nameLabel, urlLabel])
        lines.orientation = .vertical
        lines.alignment = .leading
        lines.spacing = 0
        let cell = NSTableCellView()
        cell.toolTip = title + "\n" + detail
        lines.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(lines)
        // Popisky se smí zúžit pod svou přirozenou šířku (jinak by se nezkracovaly).
        for label in [nameLabel, urlLabel] {
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        NSLayoutConstraint.activate([
            lines.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
            lines.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
            lines.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    /// Tlačítka Zavřít a Připojit vpravo dole v dialozích uložených připojení
    /// (sdílí i dialog Síť). Escape obsluhuje okno (DialogWindow.onCancel),
    /// Enter mimo tlačítko s fokusem stiskne Připojit.
    /// - Parameters:
    ///   - target: cíl akcí tlačítek
    ///   - close: akce tlačítka Zavřít (tlačítko se vytvoří)
    ///   - connect: tlačítko Připojit (dialog ho povoluje podle výběru)
    ///   - connectAction: akce tlačítka Připojit
    static func dialogButtons(target: AnyObject, close: Selector, connect: NSButton, connectAction: Selector) -> NSStackView {
        let closeButton = DialogButton(title: tr("Zavřít"), target: target, action: close)
        connect.target = target
        connect.action = connectAction
        connect.keyEquivalent = "\r"
        let stack = NSStackView(views: [closeButton, connect])
        stack.spacing = 10
        return stack
    }

    /// Tlačítka +/−/duplikovat pod seznamem uložených připojení (sdílí i dialog
    /// Síť): větší tlačítka se zřetelnějšími symboly, těsně vedle sebe.
    /// - Parameters:
    ///   - target: cíl akcí tlačítek
    ///   - add: akce tlačítka + (tlačítko se vytvoří)
    ///   - remove: tlačítko − (dialog ho povoluje podle výběru)
    ///   - duplicate: tlačítko duplikovat (dialog ho povoluje podle výběru)
    ///   - toolTips: popisky tlačítek přidat / odebrat / duplikovat
    static func listButtons(target: AnyObject, add: Selector, remove: NSButton, removeAction: Selector,
                            duplicate: NSButton, duplicateAction: Selector,
                            toolTips: (add: String, remove: String, duplicate: String)) -> NSStackView {
        let addButton = DialogButton(image: NSImage(systemSymbolName: "plus", accessibilityDescription: tr("Přidat"))!,
                                     target: target, action: add)
        remove.image = NSImage(systemSymbolName: "minus", accessibilityDescription: tr("Odebrat"))
        remove.target = target
        remove.action = removeAction
        duplicate.image = NSImage(systemSymbolName: "plus.square.on.square", accessibilityDescription: tr("Duplikovat"))
        duplicate.target = target
        duplicate.action = duplicateAction
        let symbolConfig = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        for button in [addButton, remove, duplicate] {
            button.bezelStyle = .smallSquare
            button.image = button.image?.withSymbolConfiguration(symbolConfig)
            button.widthAnchor.constraint(equalToConstant: 36).isActive = true
            button.heightAnchor.constraint(equalToConstant: 28).isActive = true
        }
        addButton.toolTip = toolTips.add
        remove.toolTip = toolTips.remove
        duplicate.toolTip = toolTips.duplicate
        let stack = NSStackView(views: [addButton, remove, duplicate])
        stack.spacing = 0
        return stack
    }

    /// Přepnutí serveru: uložit rozpracovaný formulář a načíst vybraný server.
    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = tableView.selectedRow
        guard row != editingIndex else { return }
        commitForm()
        loadForm(row >= 0 ? row : nil)
    }

    /// Vybere server v seznamu; formulář načte delegát výběru. Pokud se výběr
    /// nezměnil (např. po odebrání zůstal stejný index), načte se ručně.
    private func select(_ index: Int) {
        tableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        tableView.scrollRowToVisible(index)
        if editingIndex != index {
            commitForm()
            loadForm(index)
        }
    }

    /// Průběžná aktualizace názvu v seznamu při psaní.
    func controlTextDidChange(_ obj: Notification) {
        refreshEditingRow()
    }

    /// Překreslí řádek upravovaného serveru podle formuláře.
    private func refreshEditingRow() {
        guard let index = editingIndex else { return }
        tableView.reloadData(forRowIndexes: IndexSet(integer: index), columnIndexes: IndexSet(integer: 0))
    }

    // MARK: - Formulář

    /// Naplní formulář hodnotami serveru (heslo z Klíčenky, je-li uložené).
    private func loadForm(_ index: Int?) {
        editingIndex = index
        let server = index.map { servers[$0] } ?? ServerProfile()
        hadStoredSecret = server.savePassword
        nameField.stringValue = server.name
        kindSftp.state = server.isSftp ? .on : .off
        kindFtp.state = server.isSftp ? .off : .on
        hostField.stringValue = server.host
        portField.stringValue = String(server.port)
        userField.stringValue = server.user
        authPopup.selectItem(at: server.auth.rawValue)
        keyField.stringValue = server.keyPath
        saveSecretCheckbox.state = server.savePassword ? .on : .off
        loadedSecret = server.savePassword ? (ServerKeychain.ftp.secret(for: server.id) ?? "") : ""
        passField.stringValue = server.effectiveAuth == .password ? loadedSecret : ""
        passphraseField.stringValue = server.effectiveAuth == .keyFile ? loadedSecret : ""
        // Bez vybraného serveru je formulář neaktivní.
        let enabled = index != nil
        for control in [nameField, kindFtp, kindSftp, hostField, portField, userField, authPopup,
                        passField, keyField, keyButton, passphraseField, saveSecretCheckbox,
                        connectButton, removeButton, duplicateButton] as [NSControl] {
            control.isEnabled = enabled
        }
        updateVisibility()
    }

    /// Hodnoty formuláře přenesené do profilu (id zůstává).
    private func readForm(into server: ServerProfile) -> ServerProfile {
        var result = server
        result.name = nameField.stringValue.trimmingCharacters(in: .whitespaces)
        result.isSftp = kindSftp.state == .on
        result.host = hostField.stringValue.trimmingCharacters(in: .whitespaces)
        result.port = UInt16(portField.stringValue.trimmingCharacters(in: .whitespaces))
            ?? ServerProfile.defaultPort(sftp: result.isSftp)
        result.user = userField.stringValue.trimmingCharacters(in: .whitespaces)
        result.auth = ServerAuth(rawValue: authPopup.indexOfSelectedItem) ?? .password
        result.keyPath = keyField.stringValue.trimmingCharacters(in: .whitespaces)
        result.savePassword = saveSecretCheckbox.state == .on
        return result
    }

    /// Tajný údaj z formuláře podle ověření (heslo, nebo heslo ke klíči).
    private var formSecret: String {
        switch authMethod {
        case .password: return passField.stringValue
        case .keyFile: return passphraseField.stringValue
        case .agent: return ""
        }
    }

    /// Uloží formulář do vybraného serveru (seznam do UserDefaults jen při změně);
    /// heslo zapíše do Klíčenky (jen při změně), bez volby „Uložit heslo“ ho smaže.
    private func commitForm() {
        guard let index = editingIndex else { return }
        let server = readForm(into: servers[index])
        if server != servers[index] {
            servers[index] = server
            ServerStore.save(servers)
        }
        ServerKeychain.ftp.sync(formSecret, save: server.savePassword && server.effectiveAuth != .agent, for: server.id,
                                loaded: &loadedSecret, hadStored: &hadStoredSecret)
    }

    /// Zvolený způsob ověření podle formuláře (FTP vždy heslo).
    private var authMethod: ServerAuth {
        readForm(into: ServerProfile()).effectiveAuth
    }

    /// Zobrazí jen řádky, které platí pro protokol a způsob ověření; poznámka vysvětlí volbu.
    private func updateVisibility() {
        let sftp = kindSftp.state == .on
        let method = authMethod
        authRow.isHidden = !sftp
        passwordRow.isHidden = method != .password
        keyRow.isHidden = method != .keyFile
        passphraseRow.isHidden = method != .keyFile
        saveSecretRow.isHidden = method == .agent
        saveSecretCheckbox.title = method == .keyFile ? tr("Uložit heslo ke klíči do Klíčenky") : tr("Uložit heslo do Klíčenky")
        if editingIndex == nil {
            noteLabel.stringValue = servers.isEmpty
                ? tr("Seznam serverů je prázdný – server přidáte tlačítkem +.")
                : tr("Vyberte server v seznamu.")
            return
        }
        switch (sftp, method) {
        case (true, .keyFile):
            noteLabel.stringValue = tr("Soukromý klíč OpenSSH/PEM (ed25519, ECDSA, RSA). Veřejný klíč musí být na serveru v ~/.ssh/authorized_keys.")
        case (true, .agent):
            noteLabel.stringValue = tr("Použijí se klíče načtené v ssh-agentovi (ssh-add); zkoušejí se postupně všechny.")
        case (true, .password):
            noteLabel.stringValue = tr("Přihlášení heslem uživatele na serveru.")
        default:
            noteLabel.stringValue = tr("FTP bez šifrování – heslo se posílá nezašifrovaně.")
        }
    }

    @objc private func kindChanged(_ sender: Any?) {
        // Změna protokolu přednastaví výchozí port a uživatele.
        let sftp = kindSftp.state == .on
        let defaultPorts = [ServerProfile.defaultPort(sftp: true), ServerProfile.defaultPort(sftp: false)].map(String.init)
        if defaultPorts.contains(portField.stringValue) || portField.stringValue.isEmpty {
            portField.stringValue = String(ServerProfile.defaultPort(sftp: sftp))
        }
        if sftp && userField.stringValue == "anonymous" {
            userField.stringValue = NSUserName()
        }
        updateVisibility()
        refreshEditingRow()
    }

    @objc private func authChanged(_ sender: Any?) {
        updateVisibility()
    }

    /// Výběr souboru s klíčem (otevře ~/.ssh, ukazuje skryté soubory).
    @objc private func chooseKey(_ sender: Any?) {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.title = tr("Soubor se soukromým klíčem")
        panel.prompt = tr("Vybrat")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory() + "/.ssh")
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            // Cestu v domově zobrazíme zkráceně s „~“.
            let home = NSHomeDirectory()
            self.keyField.stringValue = url.path.hasPrefix(home + "/") ? "~" + url.path.dropFirst(home.count) : url.path
            self.updatePassphraseHint()
        }
    }

    /// Po výběru klíče: chráněný heslem → upozornit a předvybrat pole hesla ke klíči.
    private func updatePassphraseHint() {
        let path = (keyField.stringValue as NSString).expandingTildeInPath
        if sshKeyEncrypted(path: path) == true {
            noteLabel.stringValue = tr("Klíč je chráněný heslem – zadejte heslo ke klíči.")
            window?.makeFirstResponder(passphraseField)
        } else {
            updateVisibility()
        }
    }

    // MARK: - Tlačítka

    /// Nový server (FTP, výchozí hodnoty, klíč = první běžný v ~/.ssh) na konec seznamu.
    @objc private func addClicked(_ sender: Any?) {
        var server = ServerProfile()
        server.keyPath = ConnectWindowController.defaultKeyPath() ?? ""
        servers.append(server)
        tableView.reloadData()
        // Výběr uloží rozpracovaný server, nový se uloží s prvním commitem.
        select(servers.count - 1)
        ServerStore.save(servers)
        window?.makeFirstResponder(hostField)
    }

    /// Kopie vybraného serveru (nové id, název s „(kopie)“) hned za originál;
    /// uložené heslo se zkopíruje také. Kopie se vybere k úpravě.
    @objc private func duplicateClicked(_ sender: Any?) {
        guard let index = editingIndex else { return }
        commitForm()
        let original = servers[index]
        var copy = original
        copy.id = UUID()
        copy.name = tr("%@ (kopie)", original.displayName)
        if original.savePassword {
            ServerKeychain.ftp.copySecret(from: original.id, to: copy.id)
        }
        servers.insert(copy, at: index + 1)
        ServerStore.save(servers)
        // Originál zůstává na svém indexu (už uložený), kopie se vybere za ním.
        tableView.reloadData()
        select(index + 1)
        window?.makeFirstResponder(nameField)
    }

    /// Odebrání vybraného serveru po potvrzení (smaže i heslo v Klíčence).
    @objc private func removeClicked(_ sender: Any?) {
        guard let index = editingIndex, let window else { return }
        let server = servers[index]
        let response = PromptDialog.show(title: tr("Odebrat server „%@“?", server.displayName),
                                         message: tr("Server zmizí ze seznamu i z nabídky disků; uložené heslo se smaže z Klíčenky."),
                                         buttons: [tr("Odebrat")], showsCancel: true, over: window)
        guard response == 0 else { return }
        ServerKeychain.ftp.removeSecret(for: server.id)
        servers.remove(at: index)
        ServerStore.save(servers)
        // Upravovaný server už neexistuje – nic se z formuláře neukládá.
        editingIndex = nil
        tableView.reloadData()
        if servers.isEmpty {
            loadForm(nil)
        } else {
            select(min(index, servers.count - 1))
        }
    }

    /// Zavření: rozpracované úpravy se uloží.
    @objc private func closeClicked(_ sender: Any?) {
        commitForm()
        window?.sheetParent?.endSheet(window!)
    }

    @objc private func connectClicked(_ sender: Any?) {
        guard let mainController, let index = editingIndex else { return }
        commitForm()
        let server = servers[index]
        guard !server.host.isEmpty else {
            window?.makeFirstResponder(hostField)
            NSSound.beep()
            return
        }
        // Klíč: kontrola souboru a hesla ke klíči ještě před připojením.
        if server.effectiveAuth == .keyFile {
            switch sshKeyEncrypted(path: server.expandedKeyPath) {
            case nil:
                showError(tr("Soubor s klíčem „%@“ nelze přečíst.", server.keyPath))
                return
            case true? where formSecret.isEmpty:
                noteLabel.stringValue = tr("Klíč je chráněný heslem – zadejte heslo ke klíči.")
                window?.makeFirstResponder(passphraseField)
                NSSound.beep()
                return
            default:
                break
            }
        }
        // Dialog se zavře, připojení s průběhem a chybami řeší hlavní okno.
        let secret = formSecret
        let panel = targetPanel ?? mainController.activePanel
        window?.sheetParent?.endSheet(window!)
        mainController.connect(server: server, secret: secret, in: panel)
    }

    /// První existující běžný klíč v ~/.ssh (zkráceně s „~“).
    static func defaultKeyPath() -> String? {
        let home = NSHomeDirectory()
        for name in ["id_ed25519", "id_ecdsa", "id_rsa"] {
            if FileManager.default.fileExists(atPath: home + "/.ssh/" + name) {
                return "~/.ssh/" + name
            }
        }
        return nil
    }

    /// Chyba jako sheet nad dialogem (dialog zůstane otevřený k opravě).
    private func showError(_ text: String) {
        PromptDialog.show(title: tr("Připojení se nezdařilo"), message: text, over: window)
    }
}

extension CoreError {
    /// Je to zrušení operace uživatelem (není to selhání)?
    var isCancelledLike: Bool {
        if case .code(let code, _) = self, code == SAL_ERR_CANCELLED { return true }
        return false
    }
}

/// Interní prohlížeč (F3): text, obrázek, nebo hexadecimální výpis binárních dat.
/// Escape, F3 i F10 okno zavřou (jako prohlížeč Salamandera); v textu F7 / ⌘F
/// otevře vyhledávací lištu, ⌘G / ⇧⌘G skočí na další / předchozí výskyt.
final class ViewerWindowController: NSWindowController, NSWindowDelegate {
    /// Otevřená okna prohlížeče (drží kontrolery naživu; čte i self-test).
    private(set) static var openViewers: [ViewerWindowController] = []
    /// Maximum načtených dat (větší soubory se zobrazí zkráceně).
    private static let maxBytes = 8 * 1024 * 1024

    /// Otevře soubor z lokálního disku.
    static func open(path: String, title: String) {
        let url = URL(fileURLWithPath: path)
        // Obrázky zobrazíme jako obrázek, ostatní jako text / hex.
        if let image = NSImage(contentsOf: url), image.isValid, !path.lowercased().hasSuffix(".pdf") {
            show(ViewerWindowController(title: title, image: image))
            return
        }
        guard let handle = FileHandle(forReadingAtPath: path) else {
            // Prohlížeč se otevírá z hlavního okna i z okna hledání – hlášení nad aktivním oknem.
            PromptDialog.show(title: tr("Zobrazit"), message: tr("Soubor %@ nelze otevřít.", path), over: NSApp.keyWindow)
            return
        }
        let data = (try? handle.read(upToCount: maxBytes)) ?? Data()
        try? handle.close()
        let truncated = data.count >= maxBytes
        show(ViewerWindowController(title: title, text: decodeForViewing(data, truncated: truncated)))
    }

    private static func show(_ controller: ViewerWindowController) {
        openViewers.append(controller)
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
    }

    /// Text pro zobrazení: UTF-8, jinak Windows-1250/Latin-1; binární data jako hex výpis.
    private static func decodeForViewing(_ data: Data, truncated: Bool) -> String {
        let sample = data.prefix(8192)
        let zeroCount = sample.filter { $0 == 0 }.count
        var text: String
        if zeroCount > sample.count / 100 + 1 {
            text = hexDump(data.prefix(1024 * 1024))
        } else if let utf8 = String(data: data, encoding: .utf8) {
            text = utf8
        } else if let cp1250 = String(data: data, encoding: .windowsCP1250) {
            text = cp1250
        } else {
            text = String(decoding: data, as: UTF8.self)
        }
        if truncated {
            text += "\n\n" + tr("[… zobrazena jen část souboru]")
        }
        return text
    }

    /// Hexadecimální výpis po 16 bajtech s ASCII sloupcem.
    private static func hexDump(_ data: Data) -> String {
        var lines: [String] = []
        let bytes = [UInt8](data)
        var offset = 0
        while offset < bytes.count {
            let chunk = bytes[offset..<min(offset + 16, bytes.count)]
            let hex = chunk.map { String(format: "%02X", $0) }.joined(separator: " ")
            let ascii = String(chunk.map { $0 >= 32 && $0 < 127 ? Character(UnicodeScalar($0)) : "." })
            lines.append(String(format: "%08X  ", offset) + hex.padding(toLength: 48, withPad: " ", startingAt: 0) + "  " + ascii)
            offset += 16
        }
        return lines.joined(separator: "\n")
    }

    /// Okno s textem (neupravitelný NSTextView, neproporcionální písmo,
    /// systémová vyhledávací lišta s průběžným zvýrazňováním výskytů).
    private init(title: String, text: String) {
        let window = ViewerWindowController.makeWindow(title: title)
        super.init(window: window)
        window.delegate = self
        let scroll = NSTextView.scrollableTextView()
        if let textView = scroll.documentView as? NSTextView {
            textView.isEditable = false
            textView.isSelectable = true
            textView.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
            textView.string = text
            textView.textContainerInset = NSSize(width: 6, height: 6)
            textView.usesFindBar = true
            textView.isIncrementalSearchingEnabled = true
        }
        window.contentView = scroll
        window.initialFirstResponder = scroll.documentView
    }

    /// Okno s obrázkem (přizpůsobení velikosti okna).
    private init(title: String, image: NSImage) {
        let window = ViewerWindowController.makeWindow(title: title)
        super.init(window: window)
        window.delegate = self
        let imageView = NSImageView(image: image)
        imageView.imageScaling = .scaleProportionallyUpOrDown
        window.contentView = imageView
    }

    required init?(coder: NSCoder) {
        fatalError(tr("Není podporováno"))
    }

    private static func makeWindow(title: String) -> NSWindow {
        let window = ViewerWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.isReleasedWhenClosed = false
        window.center()
        return window
    }

    /// Je v okně zobrazená vyhledávací lišta textu (čte i self-test)?
    var isFindBarVisible: Bool {
        (window as? ViewerWindow)?.isFindBarVisible == true
    }

    func windowWillClose(_ notification: Notification) {
        ViewerWindowController.openViewers.removeAll { $0 === self }
    }
}

/// Okno prohlížeče: Escape, F3 a F10 ho zavřou (Escape nejdřív zavře
/// otevřenou vyhledávací lištu); F7 / ⌘F, ⌘G a ⇧⌘G ovládají hledání v textu.
private final class ViewerWindow: NSWindow {
    /// Klávesy hledání: F7 a ⌘F otevřou lištu (při otevřené předají fokus poli
    /// hledání), ⌘G / ⇧⌘G skočí na další / předchozí výskyt (bez lišty hledají
    /// text ze schránky hledání).
    private static let findShortcuts: [(shortcut: Shortcut, action: NSTextFinder.Action)] = [
        (.function(7), .showFindInterface),
        (.char("f", keyCode: 3, .command), .showFindInterface),
        (.char("g", keyCode: 5, .command), .nextMatch),
        (.char("g", keyCode: 5, [.command, .shift]), .previousMatch),
    ]

    /// Textový pohled s vyhledávací lištou (nil u obrázku).
    private var textView: NSTextView? {
        (contentView as? NSScrollView)?.documentView as? NSTextView
    }

    /// Je vyhledávací lišta textu zobrazená?
    var isFindBarVisible: Bool {
        (contentView as? NSScrollView)?.isFindBarVisible == true
    }

    // Klávesy hledání se zachytí už jako klávesové zkratky: aplikace je posílá
    // oknu dřív než hlavnímu menu, kde F7 (nový adresář), ⌘F (hledat) a ⌘G
    // (zadat cestu) patří příkazům hlavního okna.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, let textView, let action = ViewerWindow.findAction(for: event) {
            ViewerWindow.perform(action, in: textView)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    /// Akce hledání pro stisk klávesy (nil = klávesa hledání nepatří).
    /// - Parameter event: stisk klávesy
    private static func findAction(for event: NSEvent) -> NSTextFinder.Action? {
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let modifiers = Shortcut.relevantModifiers(event.modifierFlags)
        return findShortcuts.first { $0.shortcut.matches(keyCode: event.keyCode, chars: chars, modifiers: modifiers) }?.action
    }

    /// Provede akci NSTextFinder v textovém pohledu (akce se předává tagem odesílatele).
    /// - Parameters:
    ///   - action: akce hledání
    ///   - textView: textový pohled s vyhledávací lištou
    private static func perform(_ action: NSTextFinder.Action, in textView: NSTextView) {
        let sender = NSMenuItem()
        sender.tag = action.rawValue
        textView.performTextFinderAction(sender)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == KeyCode.escape {
            cancelOperation(nil)
            return
        }
        // F3 a F10 podle kódů kláves (KeyCode.functionKeys je číslováno od F1).
        if event.keyCode == KeyCode.functionKeys[2] || event.keyCode == KeyCode.functionKeys[9] {
            close()
            return
        }
        super.keyDown(with: event)
    }

    // Escape s otevřenou vyhledávací lištou zavře jen lištu a vrátí fokus do textu,
    // jinak zavře okno.
    override func cancelOperation(_ sender: Any?) {
        if isFindBarVisible, let textView {
            ViewerWindow.perform(.hideFindInterface, in: textView)
            makeFirstResponder(textView)
        } else {
            close()
        }
    }
}

/// Popup, na který se dá dostat Tabem i při vypnuté „Navigaci klávesnicí“
/// v systému (jinak by Tab skákal jen po textových polích).
final class KeyLoopPopUpButton: NSPopUpButton {
    override var canBecomeKeyView: Bool { isEnabled && !isHiddenOrHasHiddenAncestor }
}

/// Tlačítko (checkbox), na které se dá dostat Tabem i při vypnuté
/// „Navigaci klávesnicí“ v systému. Enter na něm stiskne výchozí tlačítko
/// dialogu (checkbox nepřepíná) – na rozdíl od DialogButton.
class KeyLoopButton: NSButton {
    override var canBecomeKeyView: Bool { isEnabled && !isHiddenOrHasHiddenAncestor }
}

extension NSWindow {
    /// Pevné pořadí Tabu (Shift+Tab obráceně) přes dané prvky v kruhu.
    /// Skryté a neaktivní prvky Tab přeskočí sám (canBecomeKeyView).
    /// - Parameter views: prvky v pořadí Tabu
    func setKeyViewLoop(_ views: [NSView]) {
        autorecalculatesKeyViewLoop = false
        for (view, next) in zip(views, views.dropFirst() + views.prefix(1)) {
            view.nextKeyView = next
        }
    }
}

extension NSTextField {
    /// Jednořádkové pole pro dlouhý text (cesta): text se posouvá, nezalamuje
    /// se (druhý řádek by se useknul).
    func makeSingleLineScrollable() {
        usesSingleLineMode = true
        cell?.wraps = false
        cell?.isScrollable = true
        lineBreakMode = .byClipping
    }
}

/// Výběr adresáře v systémovém dialogu (modálně, i nad jiným dialogem);
/// jde i vytvořit nový adresář.
/// - Parameter start: adresář, ve kterém dialog začne (nil = výchozí)
/// - Returns: vybraný adresář, nil při zrušení
func chooseDirectory(startingAt start: URL?) -> URL? {
    let open = NSOpenPanel()
    open.canChooseFiles = false
    open.canChooseDirectories = true
    open.canCreateDirectories = true
    open.prompt = tr("Vybrat")
    open.directoryURL = start
    return open.runModal() == .OK ? open.url : nil
}

/// Akční tlačítko dialogu: dosažitelné Tabem jako KeyLoopButton a navíc ho
/// Enter stiskne, když má fokus (rozlišuje DialogWindow podle typu);
/// mezerník ho stiskne jako každé tlačítko.
final class DialogButton: KeyLoopButton {}

/// Pole pro heslo, které jde přepnout na čitelný text („Zobrazit heslo“).
/// Na stejném místě leží NSSecureTextField a obyčejné NSTextField; viditelné
/// je vždy jen jedno (skryté Tab přeskočí) a při přepnutí se text i fokus
/// přenesou do druhého pole.
final class RevealablePasswordField: NSView {
    private let secureField = NSSecureTextField()
    private let plainField = NSTextField()

    /// Právě viditelné pole (z něj se čte zadaný text).
    private var activeField: NSTextField { isRevealed ? plainField : secureField }

    /// Zadané heslo (z právě viditelného pole).
    var stringValue: String { activeField.stringValue }

    /// Nastaví zástupný text obou polí.
    func setPlaceholder(_ placeholder: String) {
        secureField.placeholderString = placeholder
        plainField.placeholderString = placeholder
    }

    /// Zapne/vypne obě varianty pole.
    func setEnabled(_ enabled: Bool) {
        secureField.isEnabled = enabled
        plainField.isEnabled = enabled
    }

    /// Heslo je vidět jako čitelný text. Při přepnutí se text přenese do
    /// nově viditelného pole; mělo-li fokus původní pole, dostane ho nové
    /// s kurzorem na konci textu.
    var isRevealed = false {
        didSet {
            guard isRevealed != oldValue else { return }
            let oldField = isRevealed ? secureField : plainField
            let newField = activeField
            newField.stringValue = oldField.stringValue
            // Editor (field editor) má jen pole, které se právě edituje = má fokus.
            let hadFocus = oldField.currentEditor() != nil
            newField.isHidden = false
            oldField.isHidden = true
            if hadFocus, window?.makeFirstResponder(newField) == true {
                newField.currentEditor()?.selectedRange = NSRange(location: (newField.stringValue as NSString).length, length: 0)
            }
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        plainField.isHidden = true
        // Obě pole vyplní celý pohled; výšku určí jejich vlastní velikost.
        for field in [secureField, plainField] {
            field.translatesAutoresizingMaskIntoConstraints = false
            addSubview(field)
            NSLayoutConstraint.activate([
                field.topAnchor.constraint(equalTo: topAnchor),
                field.bottomAnchor.constraint(equalTo: bottomAnchor),
                field.leadingAnchor.constraint(equalTo: leadingAnchor),
                field.trailingAnchor.constraint(equalTo: trailingAnchor),
            ])
        }
    }

    required init?(coder: NSCoder) {
        fatalError(tr("Není podporováno"))
    }
}

/// Formát vytvářeného archivu (⌥F5); hodnota = pořadí v popupu Formát.
enum PackFormat: Int, CaseIterable {
    case zip = 0
    case sevenZip = 1
    case tar = 2
    case tarGz = 3

    /// Název v popupu Formát.
    var title: String {
        switch self {
        case .zip: return "ZIP"
        case .sevenZip: return "7z"
        case .tar: return "TAR"
        case .tarGz: return "TAR.GZ"
        }
    }

    /// Přípona souboru archivu (bez úvodní tečky).
    var fileExtension: String {
        switch self {
        case .zip: return "zip"
        case .sevenZip: return "7z"
        case .tar: return "tar"
        case .tarGz: return "tar.gz"
        }
    }

    /// Metody šifrování v popupu Šifrování (pořadí = index: 0 bez šifrování,
    /// 1 AES-256, 2 ZipCrypto); TAR šifrovat neumí.
    var encryptionTitles: [String] {
        switch self {
        case .zip: return [tr("Bez šifrování"), tr("AES-256 (doporučeno)"), tr("ZipCrypto (slabé, kompatibilní)")]
        case .sevenZip: return [tr("Bez šifrování"), tr("AES-256")]
        case .tar, .tarGz: return [tr("Bez šifrování")]
        }
    }

    /// Umí formát šifrovat heslem (TAR ne)?
    var supportsEncryption: Bool { encryptionTitles.count > 1 }

    /// Rozpoznávané přípony cesty (delší dřív, aby .tar.gz nebylo .gz/.tar).
    private static let suffixes: [(suffix: String, format: PackFormat)] =
        [(".tar.gz", .tarGz), (".tgz", .tarGz), (".tar", .tar), (".zip", .zip), (".7z", .sevenZip)]

    /// Přípona archivu na konci cesty a její formát (bez ohledu na velikost
    /// písmen); nil = cesta žádnou příponou archivu nekončí.
    /// - Parameter path: cesta nebo jméno souboru
    static func suffix(of path: String) -> (suffix: String, format: PackFormat)? {
        let lower = path.lowercased()
        return suffixes.first { lower.hasSuffix($0.suffix) && lower.count > $0.suffix.count }
    }

    /// Formát podle přípony cesty; nil = přípona žádnému formátu neodpovídá.
    /// - Parameter path: cesta nebo jméno souboru
    static func from(path: String) -> PackFormat? {
        suffix(of: path)?.format
    }
}

/// Volby v dialogu „Zabalit“ (pod polem s cílovou cestou): tlačítko
/// Procházet…, formát (ZIP / 7z / TAR / TAR.GZ), šifrování (žádné / AES-256
/// / u ZIPu i ZipCrypto; TAR bez šifrování), heslo a jeho potvrzení (s volbou
/// Zobrazit heslo), u 7z šifrování jmen souborů a přesun do archivu (po
/// zabalení smazat originály). Výchozí je vždy ZIP bez šifrování – pro obvyklé
/// balení do ZIPu se nic nepřenastavuje. Formát přepne i přípona napsaná do
/// cesty (.zip / .7z / .tar / .tar.gz / .tgz).
/// Všechny prvky jsou dosažitelné Tabem (KeyLoop*/DialogButton).
final class PackOptionsView: NSView {
    // Popupy a checkbox přesunu jsou v pořadí Tabu vždy (Procházet… →
    // Formát → Šifrování → Heslo → Potvrzení → Zobrazit heslo → Šifrovat
    // jména → Přesunout do archivu, Shift+Tab obráceně); hesla a Zobrazit
    // heslo jen se šifrováním, Šifrovat jména jen u 7z se šifrováním.
    private let browseButton = DialogButton(title: tr("Procházet…"), target: nil, action: nil)
    private let formatPopup = KeyLoopPopUpButton(frame: .zero, pullsDown: false)
    private let methodPopup = KeyLoopPopUpButton(frame: .zero, pullsDown: false)
    private let passwordField = RevealablePasswordField()
    private let confirmField = RevealablePasswordField()
    private let revealCheckbox = KeyLoopButton(checkboxWithTitle: tr("Zobrazit heslo"), target: nil, action: nil)
    private let namesCheckbox = KeyLoopButton(checkboxWithTitle: tr("Šifrovat i jména souborů"), target: nil, action: nil)
    private let moveCheckbox = KeyLoopButton(checkboxWithTitle: tr("Přesunout do archivu (originály smazat)"), target: nil, action: nil)
    private let noteLabel = NSTextField(wrappingLabelWithString: "")
    /// Skutečné cesty balených položek – archiv při přesunu nesmí ležet uvnitř
    /// některé z nich (smazal by se spolu s originály).
    private let sourcePaths: [String]

    /// Identifikátor checkboxu „Přesunout do archivu“ (hledá ho self-test).
    static let moveCheckboxID = NSUserInterfaceItemIdentifier("packMoveToArchive")
    /// Identifikátor popupu formátu (hledá ho self-test).
    static let formatPopupID = NSUserInterfaceItemIdentifier("packFormat")

    /// Tlačítko Procházet… (volající vybere adresář a doplní cestu do dialogu).
    var onBrowse: (() -> Void)?
    /// Uživatel přepnul formát v popupu (volající upraví příponu cesty).
    var onFormatChange: ((PackFormat) -> Void)?

    /// Po zabalení smazat originály (čte se po potvrzení dialogu).
    var moveToArchive: Bool { moveCheckbox.state == .on }

    /// Zvolený formát archivu.
    var format: PackFormat { PackFormat(rawValue: formatPopup.indexOfSelectedItem) ?? .zip }

    /// Zvolené šifrování (čte se po potvrzení dialogu). Položky popupu: 0 = bez
    /// šifrování, 1 = AES-256 (ZIP: WinZip AE-2, 7z: 7zAES), 2 = ZipCrypto (jen ZIP).
    var encryption: ZipEncryption {
        switch methodPopup.indexOfSelectedItem {
        case 1: return .aes256(passwordField.stringValue)
        case 2: return .zipCrypto(passwordField.stringValue)
        default: return .none
        }
    }

    /// Šifrovat i jména souborů (jen 7z se šifrováním).
    var encryptNames: Bool { format == .sevenZip && methodPopup.indexOfSelectedItem != 0 && namesCheckbox.state == .on }

    /// - Parameters:
    ///   - canMove: zdroj je zapisovatelný, takže jde originály po zabalení smazat
    ///   - sourcePaths: skutečné (lokální) cesty balených položek pro kontrolu cíle
    init(canMove: Bool, sourcePaths: [String]) {
        self.sourcePaths = sourcePaths
        // Šířku určí dialog při umístění, rozhoduje jen výška.
        super.init(frame: NSRect(x: 0, y: 0, width: 0, height: 248))
        browseButton.target = self
        browseButton.action = #selector(browseClicked(_:))
        formatPopup.addItems(withTitles: PackFormat.allCases.map(\.title))
        formatPopup.identifier = PackOptionsView.formatPopupID
        formatPopup.target = self
        formatPopup.action = #selector(formatPopupChanged(_:))
        methodPopup.target = self
        methodPopup.action = #selector(methodChanged(_:))
        passwordField.setPlaceholder(tr("heslo"))
        confirmField.setPlaceholder(tr("heslo znovu"))
        revealCheckbox.target = self
        revealCheckbox.action = #selector(revealChanged(_:))
        // Šifrovaná jména jsou u 7z s heslem výchozí (bez hesla pak není vidět ani obsah).
        namesCheckbox.state = .on
        moveCheckbox.isEnabled = canMove
        // Stálý identifikátor, podle kterého checkbox najde self-test.
        moveCheckbox.identifier = PackOptionsView.moveCheckboxID
        noteLabel.font = NSFont.systemFont(ofSize: 11)
        noteLabel.textColor = .secondaryLabelColor

        // Mřížka popisek + ovládací prvek, pod ní poznámka k režimu.
        let grid = NSGridView(views: [
            [NSGridCell.emptyContentView, browseButton],
            [NSTextField(labelWithString: tr("Formát:")), formatPopup],
            [NSTextField(labelWithString: tr("Šifrování:")), methodPopup],
            [NSTextField(labelWithString: tr("Heslo:")), passwordField],
            [NSTextField(labelWithString: tr("Potvrzení:")), confirmField],
            [NSGridCell.emptyContentView, revealCheckbox],
            [NSGridCell.emptyContentView, namesCheckbox],
            [NSGridCell.emptyContentView, moveCheckbox],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowSpacing = 6
        grid.translatesAutoresizingMaskIntoConstraints = false
        noteLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(grid)
        addSubview(noteLabel)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            grid.leadingAnchor.constraint(equalTo: leadingAnchor),
            passwordField.widthAnchor.constraint(equalToConstant: 240),
            confirmField.widthAnchor.constraint(equalToConstant: 240),
            noteLabel.topAnchor.constraint(equalTo: grid.bottomAnchor, constant: 6),
            noteLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            noteLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
            noteLabel.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),
        ])
        fillMethods(selecting: 0)
    }

    required init?(coder: NSCoder) {
        fatalError(tr("Není podporováno"))
    }

    // Souřadnice shora dolů – pořadí Tabu (přepočítané podle polohy) jde
    // shora dolů stejně jako v ostatním obsahu dialogu (FlippedView).
    override var isFlipped: Bool { true }

    /// Nastaví formát (např. podle přípony napsané do cesty) bez hlášení
    /// `onFormatChange`; stejný formát nic nemění.
    /// - Parameter format: nový formát
    func setFormat(_ format: PackFormat) {
        guard format != self.format else { return }
        formatPopup.selectItem(at: format.rawValue)
        fillMethods(selecting: methodPopup.indexOfSelectedItem)
    }

    @objc private func browseClicked(_ sender: Any?) {
        onBrowse?()
    }

    /// Přepnutí formátu v popupu: metody šifrování podle formátu a hlášení volajícímu.
    @objc private func formatPopupChanged(_ sender: Any?) {
        fillMethods(selecting: methodPopup.indexOfSelectedItem)
        onFormatChange?(format)
    }

    /// Naplní popup metod šifrování podle formátu a vybere položku `index`
    /// (oříznutou na nabídku formátu – ZipCrypto u 7z se tak změní na AES-256).
    private func fillMethods(selecting index: Int) {
        methodPopup.removeAllItems()
        methodPopup.addItems(withTitles: format.encryptionTitles)
        // TAR šifrovat neumí – popup jen ukazuje „Bez šifrování“.
        methodPopup.isEnabled = format.supportsEncryption
        methodPopup.selectItem(at: min(max(index, 0), methodPopup.numberOfItems - 1))
        methodChanged(nil)
    }

    /// Zobrazit heslo: obě pole přepne mezi skrytým a čitelným textem.
    @objc private func revealChanged(_ sender: Any?) {
        let revealed = revealCheckbox.state == .on
        passwordField.isRevealed = revealed
        confirmField.isRevealed = revealed
    }

    /// Hesla (i Zobrazit heslo) jsou aktivní jen se šifrováním, Šifrovat
    /// jména jen u 7z se šifrováním; poznámka popisuje kompatibilitu režimu.
    @objc private func methodChanged(_ sender: Any?) {
        let index = methodPopup.indexOfSelectedItem
        let encrypted = index != 0
        passwordField.setEnabled(encrypted)
        confirmField.setEnabled(encrypted)
        revealCheckbox.isEnabled = encrypted
        namesCheckbox.isEnabled = encrypted && format == .sevenZip
        switch (format, index) {
        case (.zip, 1):
            noteLabel.stringValue = tr("WinZip AES-256: otevře 7-Zip, WinZip, Salamander, Keka. Vestavěná Archivační utilita macOS AES neumí.")
        case (.zip, 2):
            noteLabel.stringValue = tr("ZipCrypto je snadno prolomitelné – použijte jen kvůli starým programům.")
        case (.sevenZip, 1):
            noteLabel.stringValue = tr("7z AES-256: otevře 7-Zip, Keka, The Unarchiver, WinRAR, Salamander. Se šifrovanými jmény není bez hesla vidět ani seznam souborů.")
        case (.sevenZip, _):
            noteLabel.stringValue = tr("7z (LZMA2) komprimuje lépe než ZIP; otevře 7-Zip, Keka, The Unarchiver, WinRAR, Salamander. Archiv nebude chráněn heslem.")
        case (.tar, _):
            noteLabel.stringValue = tr("TAR spojí soubory bez komprese a bez hesla; zachová unixová práva. Běžný na Linuxu a macOS.")
        case (.tarGz, _):
            noteLabel.stringValue = tr("TAR.GZ (TAR komprimovaný gzipem) – běžný na Linuxu a macOS, otevře ho i Archivační utilita. Bez hesla.")
        default:
            noteLabel.stringValue = tr("Archiv nebude chráněn heslem.")
        }
    }

    /// Text chyby voleb pro cílový archiv `url`; nil = volby jsou v pořádku.
    /// Se šifrováním musí být heslo neprázdné a obě pole stejná; při přesunu
    /// nesmí archiv ležet v přesouvaném adresáři.
    func validationMessage(for url: URL) -> String? {
        let target = url.standardizedFileURL.path
        if moveToArchive, sourcePaths.contains(where: { target == $0 || target.hasPrefix($0 + "/") }) {
            return tr("Při přesunu nelze archiv uložit do přesouvaného adresáře.")
        }
        // Bez šifrování se hesla nekontrolují.
        guard methodPopup.indexOfSelectedItem != 0 else { return nil }
        if passwordField.stringValue.isEmpty {
            return tr("Zadejte heslo pro šifrovaný archiv.")
        }
        if passwordField.stringValue != confirmField.stringValue {
            return tr("Heslo a jeho potvrzení se neshodují.")
        }
        return nil
    }
}

/// Nabídka disků (⌥F1 / ⌥F2, tlačítko disku na řádku adresáře) ve stylu
/// Change Drive menu Salamandera. Vlastní okno místo NSMenu kvůli ovládání:
/// ↑/↓ cyklí (z poslední položky na první a obráceně), Home/End, PgUp/PgDn,
/// klávesy 1–9 a dál A, B, C… vyberou položku přímo, Enter potvrdí, Escape / klik mimo zavře.
final class DriveChooser: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    /// Položka nabídky: název, cesta/popis, ikona.
    struct Entry {
        let title: String
        let detail: String
        let icon: NSImage?
    }

    /// Právě otevřená nabídka (drží kontroler naživu).
    private static var current: DriveChooser?

    private var entries: [Entry]
    private let onChoose: (Int) -> Void
    /// Skupiny přesouvatelných položek (rozsahy indexů; nabídka disků má jednu
    /// skupinu se všemi místy); položka se přesouvá jen v rámci své skupiny,
    /// ostatní („FTP/SFTP servery…“) stojí.
    let movableGroups: [Range<Int>]
    /// Přesun položky (z indexu, na index) – volající uloží nové pořadí.
    var onMove: ((Int, Int) -> Void)?
    let tableView = DriveTableView()
    /// Výběr se už zpracoval (zavření po výběru nevolá nic dalšího).
    private var finished = false

    /// Cyklický posun indexu: za koncem začíná znovu od začátku a obráceně.
    static func wrappedIndex(_ index: Int, delta: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return ((index + delta) % count + count) % count
    }

    /// Otevře nabídku pod pohledem `anchor`; `selected` = výchozí řádek (aktuální disk).
    @discardableResult
    static func show(entries: [Entry], selected: Int, movableGroups: [Range<Int>] = [], below anchor: NSView,
                     onChoose: @escaping (Int) -> Void) -> DriveChooser {
        current?.cancel()
        let chooser = DriveChooser(entries: entries, selected: selected, movableGroups: movableGroups, onChoose: onChoose)
        current = chooser
        if let window = chooser.window, let parent = anchor.window {
            // Umístění pod tlačítko (souřadnice obrazovky).
            let anchorRect = parent.convertToScreen(anchor.convert(anchor.bounds, to: nil))
            window.setFrameTopLeftPoint(NSPoint(x: anchorRect.minX, y: anchorRect.minY - 2))
            parent.addChildWindow(window, ordered: .above)
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(chooser.tableView)
        }
        return chooser
    }

    /// Vytvoří nabídku (bez zobrazení – používá i kontrola kláves bez okna).
    /// - Parameter movableGroups: skupiny přesouvatelných položek (viz movableGroups)
    init(entries: [Entry], selected: Int, movableGroups: [Range<Int>] = [], onChoose: @escaping (Int) -> Void) {
        self.entries = entries
        self.movableGroups = movableGroups
        self.onChoose = onChoose
        // Výška řádku roste s písmem okna (původně 22 bodů pro název 13 pt).
        let rowHeight = WindowFont.height(22, baseSize: 13)
        // Výška přesně na počet řádků (bez mezer mezi řádky), max. 480 bodů.
        let height = min(CGFloat(entries.count) * rowHeight + 8, 480)
        // Šířka podle nejdelší položky (text na jednom řádku): ikona, text, šipky
        // pro změnu pořadí a okraje; 380–760 bodů.
        let textWidth = entries.enumerated().map { DriveChooser.attributedTitle($1, row: $0).size().width }.max() ?? 0
        // Šířka podle nejdelšího textu (ikona a šipky podle měřítka okna), nejvýš 760 × měřítko.
        let width = min(max(380, ceil(textWidth) + 6 + WindowFont.scaled(16) + 6 + DriveChooser.arrowsWidth + 18),
                        WindowFont.scaled(760))
        let panel = DriveChooserPanel(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                                      styleMask: [.borderless], backing: .buffered, defer: false)
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.backgroundColor = .windowBackgroundColor
        super.init(window: panel)
        panel.delegate = self

        // Tabulka bez záhlaví: ikona + název + cesta.
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("drive"))
        column.width = width - 10
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.rowHeight = rowHeight
        tableView.intercellSpacing = NSSize(width: 0, height: 0)
        tableView.style = .plain
        tableView.focusRingType = .none
        // Bez vestavěného hledání psaním: číslice musí položku otevřít, ne jen
        // označit řádek, jehož text číslicí začíná.
        tableView.allowsTypeSelect = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.chooser = self
        tableView.target = self
        tableView.action = #selector(rowClicked(_:))
        let scroll = NSScrollView(frame: panel.contentView?.bounds ?? .zero)
        scroll.autoresizingMask = [.width, .height]
        scroll.documentView = tableView
        scroll.hasVerticalScroller = entries.count * Int(rowHeight) > 480
        scroll.drawsBackground = false
        // Bez automatických odsazení (okno nemá titulek) a s malým okrajem nahoře/dole.
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: 4, left: 0, bottom: 4, right: 0)
        panel.contentView = scroll
        tableView.reloadData()
        select(max(0, min(selected, entries.count - 1)))
    }

    required init?(coder: NSCoder) {
        fatalError(tr("Není podporováno"))
    }

    /// Vybraný řádek.
    var selectedIndex: Int { tableView.selectedRow }

    /// Označí řádek a posune ho do viditelné oblasti.
    func select(_ index: Int) {
        guard !entries.isEmpty else { return }
        tableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        tableView.scrollRowToVisible(index)
    }

    /// Klávesy nabídky; true = zpracováno.
    func handleKey(_ event: NSEvent) -> Bool {
        let count = entries.count
        let current = max(selectedIndex, 0)
        // ⌥↑/⌥↓ (nebo ⌘↑/⌘↓) přesune vybraný disk v pořadí.
        let flags = event.modifierFlags.intersection([.option, .command])
        if !flags.isEmpty, event.keyCode == KeyCode.up || event.keyCode == KeyCode.down {
            move(current, by: event.keyCode == KeyCode.up ? -1 : 1)
            return true
        }
        switch event.keyCode {
        case KeyCode.down:
            select(DriveChooser.wrappedIndex(current, delta: 1, count: count))
        case KeyCode.up:
            select(DriveChooser.wrappedIndex(current, delta: -1, count: count))
        case KeyCode.home, KeyCode.pageUp:
            select(0)
        case KeyCode.end, KeyCode.pageDown:
            select(count - 1)
        case KeyCode.returnKey, KeyCode.enter, KeyCode.space:
            choose(current)
        case KeyCode.escape:
            cancel()
        default:
            // Klávesy 1–9 a A, B, C… vyberou položku přímo (jako písmena disků ve Windows).
            if let index = DriveChooser.keyIndex(event), index < count {
                choose(index)
                return true
            }
            return false
        }
        return true
    }

    /// Lze položku přesunout z `index` na `target` (obě ve stejné skupině)?
    func canMove(_ index: Int, to target: Int) -> Bool {
        movableGroups.contains { $0.contains(index) && $0.contains(target) }
    }

    /// Klávesy položek v pořadí řádků: číslice 1–9, pak písmena A–Z.
    static let rowKeys = "123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ".map(String.init)

    /// Index položky podle stisknuté klávesy: 1–9 → 0–8, A–Z → 9–34
    /// (písmeno bez ⌘, ⌃ a ⌥ – ty patří jiným příkazům); nil = jiná klávesa.
    static func keyIndex(_ event: NSEvent) -> Int? {
        if let value = KeyCode.digitValue(event) {
            return value >= 1 ? value - 1 : nil
        }
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
              let key = event.charactersIgnoringModifiers?.uppercased(), key.count == 1 else { return nil }
        return rowKeys.firstIndex(of: key)
    }

    /// Přesune položku o krok nahoru/dolů (jen v rámci její skupiny).
    func move(_ index: Int, by delta: Int) {
        let target = index + delta
        guard canMove(index, to: target) else {
            NSSound.beep()
            return
        }
        entries.swapAt(index, target)
        // Mění se jen dva prohozené řádky (číslo položky, text); šipky závisí jen na indexu.
        tableView.reloadData(forRowIndexes: IndexSet([index, target]), columnIndexes: IndexSet(integer: 0))
        select(target)
        onMove?(index, target)
    }

    /// Potvrzení položky: zavřít nabídku a zavolat akci.
    func choose(_ index: Int) {
        guard !finished, index >= 0, index < entries.count else { return }
        finished = true
        closeWindow()
        onChoose(index)
    }

    /// Zrušení bez výběru.
    func cancel() {
        finished = true
        closeWindow()
    }

    private func closeWindow() {
        if let window {
            window.parent?.removeChildWindow(window)
            window.orderOut(nil)
        }
        if DriveChooser.current === self {
            DriveChooser.current = nil
        }
    }

    /// Klik mimo nabídku (ztráta fokusu) ji zavře.
    func windowDidResignKey(_ notification: Notification) {
        if !finished { cancel() }
    }

    @objc private func rowClicked(_ sender: Any?) {
        if tableView.clickedRow >= 0 {
            choose(tableView.clickedRow)
        }
    }

    // MARK: - Tabulka

    func numberOfRows(in tableView: NSTableView) -> Int {
        entries.count
    }

    /// Šířka dvojice šipek pro změnu pořadí vpravo v řádku.
    static var arrowsWidth: CGFloat { WindowFont.scaled(40) }

    /// Písmo klávesy položky (velikost podle písma okna).
    private static var keyFont: NSFont {
        NSFont.monospacedDigitSystemFont(ofSize: WindowFont.size(12), weight: .bold)
    }
    /// Sloupec klávesy: názvy všech řádků začínají na stejné tabulátorové
    /// zarážce (nejširší klávesa „W“ + mezera), i řádky bez klávesy.
    private static var keyColumnWidth: CGFloat {
        ceil(NSAttributedString(string: "W", attributes: [.font: keyFont]).size().width) + 8
    }

    /// Text řádku: klávesa položky (1–9, A–Z), tabulátor, název a šedě cesta.
    /// - Parameters:
    ///   - entry: položka
    ///   - row: řádek (od 0)
    static func attributedTitle(_ entry: Entry, row: Int) -> NSAttributedString {
        let key = row < rowKeys.count ? rowKeys[row] : ""
        let text = NSMutableAttributedString(string: key + "\t", attributes: [.font: keyFont])
        text.append(NSAttributedString(string: entry.title, attributes: [.font: WindowFont.regular(13)]))
        if !entry.detail.isEmpty {
            text.append(NSAttributedString(string: "   " + entry.detail,
                                           attributes: [.font: WindowFont.regular(11), .foregroundColor: NSColor.secondaryLabelColor]))
        }
        return text.truncatingMiddle(tabStops: [NSTextTab(textAlignment: .left, location: keyColumnWidth)])
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let entry = entries[row]
        let cell = NSTableCellView()
        let image = NSImageView(image: WindowFont.icon(entry.icon) ?? NSImage())
        // Vždy jeden řádek – dlouhý text se zkrátí uprostřed, nezalomí.
        let label = NSTextField(labelWithAttributedString: DriveChooser.attributedTitle(entry, row: row))
        label.lineBreakMode = .byTruncatingMiddle
        label.maximumNumberOfLines = 1
        label.usesSingleLineMode = true
        label.cell?.wraps = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // Šipky nahoru/dolů jen u přesouvatelných položek; na okraji skupiny neaktivní.
        let arrows = NSStackView()
        arrows.spacing = 0
        if canMove(row, to: row) {
            let arrowSpecs: [(String, Int, Selector, String)] = [
                ("chevron.up", -1, #selector(moveUpClicked(_:)), tr("Posunout nahoru (⌥↑)")),
                ("chevron.down", 1, #selector(moveDownClicked(_:)), tr("Posunout dolů (⌥↓)")),
            ]
            for (symbol, delta, action, tip) in arrowSpecs {
                let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: tip) ?? NSImage(),
                                      target: self, action: action)
                button.isBordered = false
                button.symbolConfiguration = WindowFont.symbolConfiguration
                button.toolTip = tip
                button.isEnabled = canMove(row, to: row + delta)
                button.widthAnchor.constraint(equalToConstant: DriveChooser.arrowsWidth / 2).isActive = true
                arrows.addArrangedSubview(button)
            }
        }
        for view in [image, label, arrows] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(view)
        }
        NSLayoutConstraint.activate([
            image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
            image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            image.widthAnchor.constraint(equalToConstant: WindowFont.scaled(16)),
            image.heightAnchor.constraint(equalToConstant: WindowFont.scaled(16)),
            label.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 6),
            label.trailingAnchor.constraint(lessThanOrEqualTo: arrows.leadingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            arrows.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            arrows.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            arrows.widthAnchor.constraint(equalToConstant: DriveChooser.arrowsWidth),
        ])
        return cell
    }

    /// Šipky v řádku: řádek se zjistí z pozice tlačítka v tabulce (vždy aktuální).
    @objc private func moveUpClicked(_ sender: NSButton) {
        let row = tableView.row(for: sender)
        if row >= 0 { move(row, by: -1) }
    }

    @objc private func moveDownClicked(_ sender: NSButton) {
        let row = tableView.row(for: sender)
        if row >= 0 { move(row, by: 1) }
    }
}

extension NSAttributedString {
    /// Kopie s odstavcovým stylem „zkrátit uprostřed“ – u textu s atributy
    /// rozhoduje o zalomení/zkrácení styl v textu, ne lineBreakMode políčka.
    /// - Parameter tabStops: tabulátorové zarážky (např. sloupec klávesy v nabídce disků)
    func truncatingMiddle(tabStops: [NSTextTab] = []) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingMiddle
        if !tabStops.isEmpty {
            style.tabStops = tabStops
        }
        let result = NSMutableAttributedString(attributedString: self)
        result.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: result.length))
        return result
    }
}

/// Tabulka nabídky disků – klávesy řídí DriveChooser (cyklení, číslice).
final class DriveTableView: NSTableView {
    weak var chooser: DriveChooser?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // Sledování pohybu myši po viditelné ploše tabulky; .inVisibleRect
        // drží oblast aktuální samo, stačí ji přidat jednou.
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) {
        fatalError(tr("Není podporováno"))
    }

    override func keyDown(with event: NSEvent) {
        if chooser?.handleKey(event) != true {
            super.keyDown(with: event)
        }
    }

    /// Řádek pod kurzorem se označí (jako v systémové nabídce); bez posunu
    /// seznamu, aby se při pohybu u okraje neodroloval pod myší.
    override func mouseMoved(with event: NSEvent) {
        let hoveredRow = row(at: convert(event.locationInWindow, from: nil))
        if hoveredRow >= 0, hoveredRow != selectedRow {
            selectRowIndexes(IndexSet(integer: hoveredRow), byExtendingSelection: false)
        }
    }
}

/// Okno bez rámečku, které umí být key (kvůli klávesnici).
private final class DriveChooserPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// Tlačítko s odkazem v dialogu (PromptDialog): otevře adresu ve výchozím
/// prohlížeči a dialog nechá otevřený.
struct DialogLink {
    /// Titulek tlačítka.
    let title: String
    /// Název SF Symbolu zobrazeného před titulkem.
    let symbol: String
    /// Adresa, která se otevře.
    let url: URL
}

/// Dialog operace ve stylu Salamandera (stejný vzhled jako Informace
/// o jednotce): text dotazu, volitelně ikona a vstupní pole, dole řada
/// tlačítek. Zobrazuje se jako sheet nad oknem a běží modálně, takže volající
/// dostane odpověď synchronně. Slouží kopírování, přesunu, mazání, dalším
/// dotazům a všem hlášením aplikace (místo systémového NSAlert).
final class PromptDialog: NSWindowController {
    private static let width: CGFloat = 520

    /// Vstupní pole (nil u čistě potvrzovacího dialogu).
    private var input: NSTextField?
    /// Označit po otevření jen jméno bez přípony (jinak celý text).
    private let selectsBaseName: Bool
    /// Index stisknutého tlačítka; nil = zrušeno.
    private var result: Int?
    /// Adresy tlačítek s odkazy (index = tag tlačítka).
    private var linkURLs: [URL] = []

    /// Text vstupního pole (prázdný, když dialog pole nemá); zápis ho nahradí.
    var text: String {
        get { input?.stringValue ?? "" }
        set { input?.stringValue = newValue }
    }

    /// Kontrola před zavřením akčním tlačítkem (index tlačítka); false = dialog
    /// zůstane otevřený (např. po hlášení chyby nebo zamítnutém dotazu).
    var shouldFinish: ((Int) -> Bool)?

    /// Uživatel změnil text vstupního pole (dostane nový text); zápis přes
    /// `text` se nehlásí.
    var onTextChange: ((String) -> Void)?

    /// - Parameters:
    ///   - title: titulek okna (u sheetu není vidět)
    ///   - showsHeading: zopakovat titulek jako tučný nadpis nad textem
    ///   - message: text dotazu (zalamuje se, může mít víc řádků)
    ///   - icon: ikona vlevo od textu (nil = bez ikony)
    ///   - value: výchozí text vstupního pole; nil = dialog bez pole
    ///   - secure: vstupní pole skrývá zadávaný text (heslo)
    ///   - selectsBaseName: po otevření označit jen jméno bez přípony
    ///   - buttons: titulky tlačítek zleva; první je výchozí (Enter)
    ///   - showsCancel: přidat na konec tlačítko Zrušit (Escape zavře dialog vždy)
    ///   - links: tlačítka s odkazy pod textem dotazu (otevřou prohlížeč, dialog nezavřou)
    ///   - accessory: další ovládací prvky pod vstupním polem (výška podle jejich
    ///     rámu, šířka podle dialogu); má mít `isFlipped` = true, jinak by
    ///     pořadí Tabu v něm šlo zdola nahoru
    init(title: String, showsHeading: Bool = false, message: String, icon: NSImage? = nil, value: String? = nil,
         secure: Bool = false, selectsBaseName: Bool = false, buttons: [String], showsCancel: Bool = true,
         links: [DialogLink] = [], accessory: NSView? = nil) {
        self.selectsBaseName = selectsBaseName
        // Výška je jen výchozí – buildContent ji dopočítá podle obsahu.
        let window = DialogWindow(contentRect: NSRect(x: 0, y: 0, width: PromptDialog.width, height: 0),
                                  styleMask: [.titled], backing: .buffered, defer: false)
        window.title = title
        super.init(window: window)
        window.onCancel = { [weak self] in self?.finish(nil) }
        buildContent(heading: showsHeading ? title : nil, message: message, icon: icon, value: value, secure: secure,
                     buttons: buttons, showsCancel: showsCancel, links: links, accessory: accessory)
    }

    /// Ikona výstrahy (chyby, upozornění, dotazy na nevratné akce).
    static let cautionIcon = NSImage(named: NSImage.cautionName)

    /// Zobrazí hlášení nebo dotaz bez vstupního pole a počká na odpověď.
    /// - Parameters:
    ///   - title: titulek okna
    ///   - showsHeading: zopakovat titulek jako tučný nadpis (u dotazů, kde
    ///     titulek jen opakuje text, se vynechá)
    ///   - message: text hlášení
    ///   - icon: ikona vlevo (výchozí výstraha)
    ///   - buttons: titulky tlačítek; první je výchozí (Enter)
    ///   - showsCancel: přidat tlačítko Zrušit
    ///   - links: tlačítka s odkazy pod textem (otevřou prohlížeč, dialog nezavřou)
    ///   - parent: okno, nad kterým se dialog zobrazí (nil = samostatné okno)
    /// - Returns: index stisknutého tlačítka, nil při zrušení (Escape)
    @discardableResult
    static func show(title: String, showsHeading: Bool = true, message: String, icon: NSImage? = cautionIcon,
                     buttons: [String] = ["OK"], showsCancel: Bool = false, links: [DialogLink] = [],
                     over parent: NSWindow?) -> Int? {
        PromptDialog(title: title, showsHeading: showsHeading, message: message, icon: icon, buttons: buttons,
                     showsCancel: showsCancel, links: links).run(over: parent)
    }

    required init?(coder: NSCoder) {
        fatalError(tr("Není podporováno"))
    }

    /// Rozvržení: ikona a text dotazu, pod ním vstupní pole, čára a tlačítka
    /// uprostřed. Výška dialogu se dopočítá podle textu dotazu.
    private func buildContent(heading: String?, message: String, icon: NSImage?, value: String?, secure: Bool,
                              buttons: [String], showsCancel: Bool, links: [DialogLink], accessory: NSView?) {
        let width = PromptDialog.width
        let margin: CGFloat = 16
        let content = FlippedView(frame: NSRect(x: 0, y: 0, width: width, height: 0))
        var y: CGFloat = margin

        // S ikonou se text i vstupní pole odsadí doprava (jako u Informací o jednotce).
        var textX = margin
        if let icon {
            content.place(NSImageView(image: icon), NSRect(x: 18, y: y, width: 36, height: 36))
            textX = 70
        }
        let textWidth = width - textX - margin

        // Tučný nadpis (u sheetu nahrazuje neviditelný titulek okna).
        if let heading {
            let headingLabel = NSTextField(wrappingLabelWithString: heading)
            headingLabel.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
            headingLabel.isSelectable = true
            let headingHeight = ceil(headingLabel.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: textWidth, height: 10000)).height ?? 17)
            content.place(headingLabel, NSRect(x: textX, y: y, width: textWidth, height: headingHeight))
            y += headingHeight + 6
        }

        // Text dotazu: zalomený, výška podle obsahu.
        let label = NSTextField(wrappingLabelWithString: message)
        label.isSelectable = true
        let labelHeight = ceil(label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: textWidth, height: 10000)).height ?? 17)
        content.place(label, NSRect(x: textX, y: y, width: textWidth, height: labelHeight))
        y += labelHeight + 8

        // Tlačítka s odkazy v řadě pod textem, zarovnaná s textem vlevo; tlačítko,
        // které se do šířky textu nevejde, přejde na další řádek.
        if !links.isEmpty {
            linkURLs = links.map(\.url)
            let linkHeight: CGFloat = 28
            var linkX = textX
            for (index, link) in links.enumerated() {
                let image = NSImage(systemSymbolName: link.symbol, accessibilityDescription: nil) ?? NSImage()
                let button = DialogButton(title: link.title, image: image, target: self, action: #selector(linkClicked(_:)))
                button.imagePosition = .imageLeading
                button.tag = index
                let buttonWidth = ceil(button.fittingSize.width) + 12
                if linkX > textX && linkX + buttonWidth > textX + textWidth {
                    linkX = textX
                    y += linkHeight + 6
                }
                content.place(button, NSRect(x: linkX, y: y, width: buttonWidth, height: linkHeight))
                linkX += buttonWidth + 8
            }
            y += linkHeight + 8
        }

        if let value {
            // Jednořádkové pole: dlouhá cesta se posouvá, nezalamuje se (jinak by se
            // druhý řádek useknul).
            let field = secure ? NSSecureTextField(string: value) : NSTextField(string: value)
            field.makeSingleLineScrollable()
            content.place(field, NSRect(x: textX, y: y, width: textWidth, height: 24))
            input = field
            // Psaní do pole hlásí volajícímu (onTextChange).
            NotificationCenter.default.addObserver(self, selector: #selector(inputTextChanged(_:)),
                                                   name: NSControl.textDidChangeNotification, object: field)
            y += 24 + 8
        }
        if let accessory {
            content.place(accessory, NSRect(x: textX, y: y, width: textWidth, height: accessory.frame.height))
            y += accessory.frame.height + 8
        }
        // Bez pole musí text pokrýt aspoň výšku ikony.
        if icon != nil { y = max(y, margin + 36 + 8) }

        y = content.addSeparator(y: y)

        // Tlačítka: akční zleva (tag = index), nakonec případně Zrušit; řada je uprostřed.
        // Tlačítka jsou dosažitelná Tabem a Enter stiskne to s fokusem (DialogButton).
        var views: [NSButton] = []
        for (index, title) in buttons.enumerated() {
            let button = DialogButton(title: title, target: self, action: #selector(buttonClicked(_:)))
            button.tag = index
            if index == 0 { button.keyEquivalent = "\r" }
            views.append(button)
        }
        // Escape (i ⌘.) obsluhuje okno (DialogWindow.onCancel), tlačítko zkratku nepotřebuje.
        if showsCancel {
            views.append(DialogButton(title: tr("Zrušit"), target: self, action: #selector(cancelClicked(_:))))
        }
        // Šířka podle titulku, nejméně 110 (jako tlačítko Zavřít u Informací o jednotce).
        let gap: CGFloat = 10
        let widths = views.map { max(110, ceil($0.fittingSize.width) + 12) }
        var x = (width - widths.reduce(0, +) - gap * CGFloat(views.count - 1)) / 2
        for (button, buttonWidth) in zip(views, widths) {
            content.place(button, NSRect(x: x, y: y, width: buttonWidth, height: 28))
            x += buttonWidth + gap
        }
        y += 28 + margin

        content.setFrameSize(NSSize(width: width, height: y))
        window?.setContentSize(NSSize(width: width, height: y))
        window?.contentView = content
        // Fokus do pole; bez pole na výchozí tlačítko. Pořadí Tabu podle polohy
        // prvků (shora dolů, zleva doprava) včetně tlačítek a doplňků.
        window?.initialFirstResponder = input ?? views.first
        window?.autorecalculatesKeyViewLoop = true
    }

    /// Zobrazí dialog jako sheet nad oknem a čeká na odpověď.
    /// - Parameter parent: okno, nad kterým se sheet zobrazí (nil = samostatné modální okno)
    /// - Returns: index stisknutého tlačítka, nil při zrušení
    func run(over requestedParent: NSWindow?) -> Int? {
        guard let window else { return nil }
        // Má-li okno už otevřený sheet (dialog serverů apod.), dialog se zobrazí
        // nad ním – jinak by čekal ve frontě a modální smyčka by uvízla.
        var parent = requestedParent
        while let sheet = parent?.attachedSheet { parent = sheet }
        if let parent {
            parent.beginSheet(window)
        } else {
            window.center()
        }
        // Výběr textu až po zobrazení (field editor vzniká při aktivaci pole).
        if let input {
            let wholeName = !selectsBaseName
            DispatchQueue.main.async {
                guard let editor = input.currentEditor() else { return }
                selectBaseName(of: input.stringValue, in: editor, wholeName: wholeName)
            }
        }
        NSApp.runModal(for: window)
        // Sheet je nutné ukončit přes endSheet na rodiči, jinak rodičovské okno
        // zůstane v modálním stavu; orderOut ho schová hned (bez čekání na animaci).
        parent?.endSheet(window)
        window.orderOut(nil)
        return result
    }

    /// Uloží odpověď a ukončí modální smyčku.
    private func finish(_ index: Int?) {
        result = index
        NSApp.stopModal()
    }

    /// Změna textu vstupního pole uživatelem → `onTextChange`.
    @objc private func inputTextChanged(_ notification: Notification) {
        onTextChange?(text)
    }

    @objc private func buttonClicked(_ sender: NSButton) {
        if let shouldFinish, !shouldFinish(sender.tag) { return }
        finish(sender.tag)
    }

    /// Tlačítko s odkazem: otevře adresu v prohlížeči, dialog zůstane otevřený.
    @objc private func linkClicked(_ sender: NSButton) {
        NSWorkspace.shared.open(linkURLs[sender.tag])
    }

    @objc private func cancelClicked(_ sender: Any?) {
        finish(nil)
    }
}

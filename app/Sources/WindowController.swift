// SPDX-FileCopyrightText: 2026 Open Samandarin Authors
// SPDX-License-Identifier: GPL-2.0-or-later

// Hlavní okno ve stylu Salamandera: horní nástrojová lišta, lišta disků,
// dva panely s prostřední lištou, řádek vestavěného terminálu (⌘F12 ho
// roztáhne na celé okno) a lišta F-kláves. Obsahuje veškeré příkazy (F2–F12,
// Ctrl/Alt varianty) a směrování kláves. Oken může být víc (⌘N), každé má
// vlastní panely i terminál.

import AppKit

/// Hlavní kontroler okna (dual-pane).
final class MainWindowController: NSWindowController, NSWindowDelegate, PanelDelegate, PanelInputHandler, NSMenuItemValidation {
    /// Panely – leftPanel je vždy ten, který je právě vlevo (⌘U je prohodí).
    private(set) var leftPanel: PanelController
    private(set) var rightPanel: PanelController
    private var leftView: PanelView
    private var rightView: PanelView
    /// Aktivní (zdrojový) panel.
    private(set) var activePanel: PanelController

    private let panelStack = NSStackView()
    private let topBar: CommandBar
    private let middleBar: CommandBar
    private let driveBar = DriveBar()
    /// Vestavěný terminál: jeden řádek pod panely, nebo celé okno (⌘F12).
    let terminalPane = TerminalPane()
    let functionBar = FunctionKeyBar()
    /// Lišta disků a panely – při terminálu roztaženém na celé okno jsou skryté.
    private let panelArea = NSView()
    /// Vazby rozložení pro řádek terminálu pod panely a pro terminál přes celé okno.
    private var lineLayout: [NSLayoutConstraint] = []
    private var fullLayout: [NSLayoutConstraint] = []

    /// Progress dialog (pokud běží operace).
    private var progressDialog: ProgressDialog?
    /// Otevřený sheet (FTP, hledání) – drží kontroler naživu po dobu zobrazení.
    var sheetController: NSWindowController?
    /// Monitory klávesnice (F-klávesy, Tab, modifikátory pro lištu F-kláves).
    private var keyMonitor: Any?
    private var flagsMonitor: Any?
    /// Pozorovatelé oznámení (aktivace aplikace, nastavení); odhlásí se při
    /// zavření okna.
    private var appObservers: [NSObjectProtocol] = []

    /// Jméno automatického ukládání polohy okna.
    private static let frameAutosaveName = "MicroCommanderMain"
    /// Vazba „oba panely stejně široké“ (po prohození panelů se nahrazuje novou).
    private var equalWidthConstraint: NSLayoutConstraint?

    /// Neaktivní (cílový) panel.
    var inactivePanel: PanelController { activePanel === leftPanel ? rightPanel : leftPanel }

    /// Vytvoří hlavní okno.
    /// - Parameter source: okno, ze kterého se otevírá nové (⌘N) – nové okno
    ///   převezme adresáře jeho panelů a postaví se šikmo pod něj; nil = první
    ///   okno aplikace (uložené adresáře a poloha)
    init(openedFrom source: MainWindowController? = nil) {
        // Oba panely nad celým lokálním diskem – cesty ve VFS jsou reálné cesty.
        // Výchozí adresáře: jako ve zdrojovém okně, jinak naposledy otevřené
        // (pokud ještě existují), jinak domov a „/“.
        let disk = Vfs.localDisk
        let leftPath = source?.leftPanel.nearestLocalPath ?? Self.savedDirectory("leftPanelPath") ?? NSHomeDirectory()
        let rightPath = source?.rightPanel.nearestLocalPath ?? Self.savedDirectory("rightPanelPath") ?? "/"
        leftPanel = PanelController(location: Location(vfs: disk, path: leftPath))
        rightPanel = PanelController(location: Location(vfs: disk, path: rightPath))
        leftView = PanelView(panel: leftPanel)
        rightView = PanelView(panel: rightPanel)
        activePanel = leftPanel

        topBar = CommandBar(entries: [
            (.back, "chevron.left", tr("Zpět (⌥←)")),
            (.forward, "chevron.right", tr("Vpřed (⌥→)")),
            (.up, "arrow.turn.left.up", tr("Nadřazený adresář (⌫)")),
            (.root, "arrow.up.to.line", tr("Kořenový adresář (⌘\\)")),
            (.home, "house", tr("Domovský adresář")),
            nil,
            (.refresh, "arrow.clockwise", tr("Obnovit (⌘R)")),
            (.swap, "arrow.left.arrow.right", tr("Prohodit panely (⌘U)")),
            (.sameDirOther, "arrow.right.to.line.square", tr("Poslat aktuální adresář do druhého panelu (⌘. / ⌃.)")),
            (.sameDir, "arrow.left.to.line.square", tr("Převzít adresář z druhého panelu (⌘⇧. / ⌃⇧.)")),
            nil,
            (.selectMask, "plus.square", tr("Označit podle masky (Num +)")),
            (.unselectMask, "minus.square", tr("Odznačit podle masky (Num −)")),
            (.invertMarks, "plusminus", tr("Invertovat označení (Num *)")),
            nil,
            (.find, "magnifyingglass", tr("Vyhledat soubory a adresáře (⌥F7, ⌃F)")),
            (.compare, "rectangle.split.2x1", tr("Porovnat adresáře (⌃F10)")),
            (.calcSize, "sum", tr("Spočítat velikost (⌥F10)")),
            (.toggleHidden, "eye", tr("Zobrazovat skryté soubory (⌃H)")),
            (.viewMenu, "square.grid.2x2", tr("Režim zobrazení panelu (⌥1–⌥6)")),
            nil,
            (.connect, "network", tr("FTP/SFTP servery (F11)")),
            (.network, NetworkShare.symbolName, tr("Síť – sdílené složky Windows (⇧F11)")),
            (.disconnect, "eject", tr("Odpojit / zavřít archiv (F12)")),
            (.terminal, "terminal", tr("Terminal.app v adresáři (F9)")),
            nil,
            (.terminalFull, MainWindowController.terminalFullSymbol(expanded: false), tr("Terminál na celé okno a zpět (⌘F12)")),
            (.terminalNewTab, "plus.rectangle.on.rectangle", tr("Nová záložka terminálu (⌘T)")),
            (.newWindow, "macwindow.badge.plus", tr("Nové okno (⌘N)")),
        ], vertical: false)

        middleBar = CommandBar(entries: [
            (.copy, "doc.on.doc", tr("Kopírovat (F5)")),
            (.move, "arrow.right.doc.on.clipboard", tr("Přesunout (F6)")),
            (.mkdir, "folder.badge.plus", tr("Nový adresář (F7)")),
            (.delete, "trash", tr("Smazat do koše (F8, ⇧F8 trvale)")),
            nil,
            (.rename, "pencil", tr("Přejmenovat (F2)")),
            (.view, "eye.square", tr("Zobrazit (F3)")),
            (.edit, "square.and.pencil", tr("Upravit (F4)")),
            (.newFile, "doc.badge.plus", tr("Nový soubor (⇧F4)")),
            nil,
            (.pack, "archivebox", tr("Zabalit do ZIP, 7z nebo TAR (⌥F5)")),
            (.unpack, "shippingbox.and.arrow.backward", tr("Rozbalit (⌥F6)")),
        ], vertical: true)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "MicroCommander"
        window.minSize = NSSize(width: 820, height: 460)
        super.init(window: window)
        window.delegate = self
        if let sourceWindow = source?.window {
            // Další okno: stejně velké, posunuté tak, aby byly vidět oba titulky.
            window.setFrame(sourceWindow.frame, display: false)
            let topLeft = NSPoint(x: sourceWindow.frame.minX, y: sourceWindow.frame.maxY)
            window.setFrameTopLeftPoint(sourceWindow.cascadeTopLeft(from: topLeft))
        } else {
            // Polohu si pamatuje jen první okno (jméno ukládání může mít jediné okno).
            window.setFrameAutosaveName(MainWindowController.frameAutosaveName)
            if !window.setFrameUsingName(MainWindowController.frameAutosaveName) {
                window.center()
            }
        }

        buildLayout()
        wireCallbacks()
        installKeyMonitors()
        restoreSettings(from: source)

        leftPanel.reload()
        rightPanel.reload()
        activate(leftPanel)
    }

    required init?(coder: NSCoder) {
        fatalError(tr("Není podporováno"))
    }

    deinit {
        removeMonitorsAndObservers()
    }

    /// Odhlásí monitory kláves a pozorovatele oznámení (zavření okna, zánik
    /// kontroleru; opakované volání nevadí).
    private func removeMonitorsAndObservers() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let flagsMonitor { NSEvent.removeMonitor(flagsMonitor) }
        keyMonitor = nil
        flagsMonitor = nil
        appObservers.forEach { NotificationCenter.default.removeObserver($0) }
        appObservers = []
    }

    // MARK: - Životní cyklus okna

    /// Okno, které je právě hlavní, dostává příkazy z menu.
    func windowDidBecomeMain(_ notification: Notification) {
        AppDelegate.shared?.activeController = self
    }

    /// Zavření okna: uloží adresáře panelů, ukončí shell terminálu a odhlásí
    /// monitory kláves a pozorovatele (kontroler pak může zaniknout).
    func windowWillClose(_ notification: Notification) {
        savePanelPaths()
        terminalPane.shutdown()
        removeMonitorsAndObservers()
        AppDelegate.shared?.windowClosed(self)
    }

    // MARK: - Rozvržení

    /// Svislé skládání: lišta, plocha panelů (disky, panely + prostřední lišta),
    /// řádek terminálu a F-klávesy. Terminál má dvě rozložení: jeden řádek pod
    /// panely, nebo celou plochu pod nástrojovou lištou (panely jsou pak skryté).
    private func buildLayout() {
        let container = NSView()
        panelStack.orientation = .horizontal
        panelStack.spacing = 0
        panelStack.distribution = .fill
        panelStack.alignment = .height
        panelStack.translatesAutoresizingMaskIntoConstraints = false
        panelStack.addArrangedSubview(leftView)
        panelStack.addArrangedSubview(middleBar)
        panelStack.addArrangedSubview(rightView)
        pinEqualPanelWidths()

        let separators = (0..<3).map { _ -> NSBox in
            let box = NSBox()
            box.boxType = .separator
            box.translatesAutoresizingMaskIntoConstraints = false
            return box
        }
        // Vloží pohled přes celou šířku nadřazeného pohledu.
        func addFullWidth(_ view: NSView, to parent: NSView) {
            view.translatesAutoresizingMaskIntoConstraints = false
            parent.addSubview(view)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: parent.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: parent.trailingAnchor),
            ])
        }
        // Řetěz shora dolů přes celou šířku nadřazeného pohledu.
        func stack(_ views: [NSView], in parent: NSView) {
            var previous = parent.topAnchor
            for view in views {
                addFullWidth(view, to: parent)
                view.topAnchor.constraint(equalTo: previous).isActive = true
                previous = view.bottomAnchor
            }
        }
        // Plocha panelů: lišta disků, panely a oddělovač nad řádkem terminálu.
        stack([driveBar, separators[1], panelStack, separators[2]], in: panelArea)
        separators[2].bottomAnchor.constraint(equalTo: panelArea.bottomAnchor).isActive = true
        stack([topBar, separators[0], panelArea], in: container)

        addFullWidth(terminalPane, to: container)
        addFullWidth(functionBar, to: container)
        // Plocha terminálu roztaženého na celé okno; tuto výšku má terminál pořád,
        // v režimu jednoho řádku je z něj jen vidět řádek s kurzorem.
        let terminalArea = NSLayoutGuide()
        container.addLayoutGuide(terminalArea)
        NSLayoutConstraint.activate([
            terminalArea.topAnchor.constraint(equalTo: separators[0].bottomAnchor),
            terminalArea.bottomAnchor.constraint(equalTo: functionBar.topAnchor),
            terminalPane.bottomAnchor.constraint(equalTo: functionBar.topAnchor),
            functionBar.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        terminalPane.bind(expandedHeight: terminalArea.heightAnchor)
        // Výšku terminálu pod panely určuje on sám: jeden řádek, s více
        // záložkami navíc lišta záložek.
        lineLayout = [panelArea.bottomAnchor.constraint(equalTo: terminalPane.topAnchor)]
        // Skryté panely si při roztaženém terminálu drží plochu pod ním (bez
        // vazby by jejich výška nebyla určená).
        fullLayout = [
            panelArea.bottomAnchor.constraint(equalTo: functionBar.topAnchor),
            terminalPane.topAnchor.constraint(equalTo: terminalArea.topAnchor),
        ]
        NSLayoutConstraint.activate(lineLayout)
        window?.contentView = container
        terminalPane.applyColors()
    }

    /// Oba panely stejně široké. Vazba se váže na konkrétní dvojici pohledů,
    /// proto se po prohození panelů stará zruší a vytvoří nová (jinak by
    /// s každým ⌘U jedna přibyla).
    private func pinEqualPanelWidths() {
        equalWidthConstraint?.isActive = false
        let constraint = leftView.widthAnchor.constraint(equalTo: rightView.widthAnchor)
        constraint.isActive = true
        equalWidthConstraint = constraint
    }

    /// Uložený adresář panelu z předvoleb, pokud stále existuje (jinak nil).
    private static func savedDirectory(_ key: String) -> String? {
        guard let path = UserDefaults.standard.string(forKey: key) else { return nil }
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue ? path : nil
    }

    /// Lokální adresář panelu pro obnovení po dalším spuštění: na disku aktuální
    /// cesta, v archivu či na FTP nejbližší lokální adresář, ze kterého se vešlo.
    private static func restorableDirectory(of panel: PanelController) -> String? {
        panel.nearestLocalPath
    }

    /// Uloží adresáře obou panelů pro další spuštění (zavření okna, ukončení
    /// aplikace); ne při self-testu / kontrole kláves – ty pracují v dočasných
    /// adresářích. S více okny platí adresáře toho, které se ukládalo poslední.
    func savePanelPaths() {
        guard !AppDelegate.isAutomatedRun else { return }
        // Nastavení › Obecné: bez ukládání se příště otevřou výchozí adresáře.
        let save = Settings.savePanelPaths
        let defaults = UserDefaults.standard
        defaults.set(save ? Self.restorableDirectory(of: leftPanel) : nil, forKey: "leftPanelPath")
        defaults.set(save ? Self.restorableDirectory(of: rightPanel) : nil, forKey: "rightPanelPath")
    }

    /// Obnoví volby okna: skryté soubory a režimy zobrazení obou stran –
    /// převzaté ze zdrojového okna (⌘N), jinak uložené.
    /// - Parameter source: okno, ze kterého se toto otevírá (nil = první okno)
    private func restoreSettings(from source: MainWindowController?) {
        applyHiddenFiles()
        let defaults = UserDefaults.standard
        if let mode = source?.leftView.viewMode ?? ViewMode(rawValue: defaults.integer(forKey: "viewModeLeft")) {
            leftView.viewMode = mode
        }
        if let mode = source?.rightView.viewMode ?? ViewMode(rawValue: defaults.integer(forKey: "viewModeRight")) {
            rightView.viewMode = mode
        }
    }

    /// Napojení lišt a panelů na příkazy.
    private func wireCallbacks() {
        for (panel, view) in [(leftPanel, leftView), (rightPanel, rightView)] {
            panel.delegate = self
            view.inputHandler = self
        }
        topBar.onCommand = { [weak self] in self?.perform($0) }
        middleBar.onCommand = { [weak self] in self?.perform($0) }
        // Prostřední lišta a skryté soubory podle nastavení; změna (v Nastavení
        // nebo v jiném okně) se projeví hned.
        middleBar.setCollapsed(!Settings.showMiddleBar)
        let center = NotificationCenter.default
        appObservers.append(center.addObserver(forName: Settings.changed, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.middleBar.setCollapsed(!Settings.showMiddleBar)
            if self.applyHiddenFiles() { self.updateChrome() }
        })
        // Barevné schéma: panely a terminál si znovu načtou barvy.
        appObservers.append(center.addObserver(forName: Settings.colorSchemeChanged, object: nil, queue: .main) { [weak self] _ in
            self?.leftView.applyColorScheme()
            self?.rightView.applyColorScheme()
            self?.terminalPane.applyColors()
        })
        // Písmo okna: řádky panelů, lišty a terminál.
        appObservers.append(center.addObserver(forName: Settings.windowFontChanged, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.topBar.applyWindowFont()
            self.middleBar.applyWindowFont()
            self.leftView.applyWindowFont()
            self.rightView.applyWindowFont()
            self.driveBar.applyWindowFont()
            self.functionBar.applyWindowFont()
            self.terminalPane.applyWindowFont()
        })
        // Písmo panelu: nová výška řádků a překreslení obou panelů.
        appObservers.append(center.addObserver(forName: Settings.panelFontChanged, object: nil, queue: .main) { [weak self] _ in
            self?.leftView.applyPanelFont()
            self?.rightView.applyPanelFont()
        })
        functionBar.onCommand = { [weak self] in self?.perform($0) }
        driveBar.onPlace = { [weak self] place in
            guard let self else { return }
            self.open(place, in: self.activePanel)
        }
        driveBar.onEditPlaces = { [weak self] in self?.perform(.editPlaces) }
        driveBar.onCommand = { [weak self] in self?.perform($0) }
        // Terminál: nový shell startuje v adresáři aktivního panelu, „cd“
        // v shellu přesune aktivní panel a po doběhnutí příkazu se panely obnoví.
        terminalPane.startDirectory = { [weak self] in self?.activePanel.nearestLocalPath }
        terminalPane.onDirectoryChanged = { [weak self] directory in self?.followTerminal(to: directory) }
        terminalPane.onCommandFinished = { [weak self] in self?.reloadPanels() }
        terminalPane.onShellExited = { [weak self] in self?.setTerminalExpanded(false) }
        terminalPane.onRequestFullWindow = { [weak self] in self?.setTerminalExpanded(true) }
    }

    /// Monitory: F-klávesy a Tab nad celým oknem, modifikátory pro lištu F-kláves.
    private func installKeyMonitors() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // Diagnostický záznam kláves (zapíná `defaults write com.github.svopex.microcommander keyLog -bool YES`).
            // Monitor má každé hlavní okno – zapisuje jen první z nich, jinak by
            // byla každá klávesa v záznamu tolikrát, kolik je oken.
            if KeyLog.enabled, let controller = self, AppDelegate.shared?.windowControllers.first === controller {
                KeyLog.write(event, responder: event.window?.firstResponder)
            }
            guard let self, let window = self.window, event.window === window,
                  window.attachedSheet == nil, NSApp.modalWindow == nil else { return event }
            let inTerminal = self.terminalPane.hasFocus
            let fullTerminal = self.terminalPane.isExpanded
            // ⌘0–⌘9: místo z nabídky disků se zkratkou do aktivního panelu. V terminálu
            // má přednost příkaz se stejnou klávesou (výchozí ⌘1–⌘9 = záložky terminálu).
            let command = self.command(forKey: event)
            if !fullTerminal, !(inTerminal && command != nil), let digit = KeyCode.commandDigit(event),
               let place = PlaceStore.place(forShortcut: digit) {
                self.open(place, in: self.activePanel)
                return nil
            }
            // Klávesové zkratky příkazů (Nastavení › Klávesnice) dřív než menu a panel:
            // F-klávesy fungují odkudkoli, v textovém poli se nepoužijí zkratky
            // potřebné pro psaní (viz Shortcut.isTextEditing), v terminálu jen
            // některé (viz allowsShortcut).
            if let command {
                self.perform(command)
                return nil
            }
            // Terminál přes celé okno dostane všechny ostatní klávesy.
            if fullTerminal {
                if inTerminal { self.terminalPane.noteKey(event) }
                return event
            }
            let modifiers = event.modifierFlags.intersection([.shift, .control, .option, .command])
            if inTerminal {
                // PgUp/PgDn listují panelem (jeden řádek terminálu není kam posouvat);
                // ostatní klávesy patří shellu – Tab doplňuje, šipky listují historií.
                if event.keyCode == KeyCode.pageUp || event.keyCode == KeyCode.pageDown, modifiers.isEmpty {
                    _ = self.panelView(self.view(of: self.activePanel), keyDown: event)
                    return nil
                }
                self.terminalPane.noteKey(event)
                return event
            }
            // Tab v panelu přepíná panely (jako Salamander).
            if event.keyCode == KeyCode.tab, event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
               isPanelResponder(window.firstResponder) {
                self.activate(self.inactivePanel)
                return nil
            }
            return event
        }
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.functionBar.update(modifiers: event.modifierFlags)
            return event
        }
        // Puštění modifikátoru v jiné aplikaci (např. po přepnutí ⌘Tab) aplikace
        // nedostane – lišta F-kláves by zůstala ve vrstvě Ctrl/Shift/Alt. Při
        // deaktivaci se vrátí základní vrstva, při aktivaci aktuální stav kláves.
        let center = NotificationCenter.default
        appObservers += [
            center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                self?.functionBar.update(modifiers: [])
            },
            center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                self?.functionBar.update(modifiers: NSEvent.modifierFlags)
            },
        ]
    }

    /// Příkaz pro stisknutou klávesu podle platných zkratek; v textovém poli
    /// (úprava cesty či jména, terminál) bez zkratek potřebných pro psaní.
    func command(forKey event: NSEvent) -> Command? {
        guard let command = KeyBindings.command(for: event, textEditing: !isPanelResponder(window?.firstResponder)),
              allowsShortcut(command, key: event) else { return nil }
        return command
    }

    /// Smí se klávesa použít jako zkratka příkazu? Terminál s fokusem si většinu
    /// kláves nechává: roztažený přes celé okno všechny kromě příkazů, které
    /// s ním počítají (⌘F12, záložky terminálu, ⌘N); v jednom řádku patří aplikaci F-klávesy
    /// a zkratky s ⌘, zbytek (⌃písmeno, ⌥znak…) shellu.
    private func allowsShortcut(_ command: Command, key event: NSEvent) -> Bool {
        if terminalPane.isExpanded { return command.worksInFullTerminal }
        // Záložky podle čísla jen s fokusem v terminálu – v panelu patří ⌘číslice místům.
        if command.terminalTabNumber != nil { return terminalPane.hasFocus }
        // Pohyb a označování v panelu jen s fokusem v panelu.
        if command.needsPanelFocus { return isPanelResponder(window?.firstResponder) }
        guard terminalPane.hasFocus else { return true }
        if command.worksInTerminalLine { return true }
        // Klávesy pohybu a mazání (⌘⌫, ⌥←, ⌘↑…) patří v řádku terminálu shellu.
        if Shortcut.navigationKeys.contains(event.keyCode) { return false }
        return KeyCode.functionKeys.contains(event.keyCode) || event.modifierFlags.contains(.command)
    }

    // MARK: - Aktivní panel

    /// Udělá panel aktivním (zvýraznění řádku adresáře, fokus tabulky).
    func activate(_ panel: PanelController) {
        let changed = activePanel !== panel
        activePanel = panel
        leftPanel.isActive = panel === leftPanel
        rightPanel.isActive = panel === rightPanel
        if changed {
            leftPanel.endQuickSearch()
            rightPanel.endQuickSearch()
        }
        leftView.refreshAppearance()
        rightView.refreshAppearance()
        if !terminalPane.hasFocus {
            focusActivePanel()
        }
        updateChrome()
    }

    /// Fokus klávesnice do tabulky aktivního panelu; při terminálu roztaženém
    /// na celé okno (panely nejsou vidět) do terminálu.
    func focusActivePanel() {
        if terminalPane.isExpanded {
            terminalPane.focus()
            return
        }
        let target = view(of: activePanel).focusView
        if window?.firstResponder !== target {
            window?.makeFirstResponder(target)
        }
    }

    /// Pohled panelu.
    private func view(of panel: PanelController) -> PanelView {
        panel === leftPanel ? leftView : rightView
    }

    /// Obnoví řádky adresáře, informační řádky a titulek okna; terminál
    /// požádá o přechod do adresáře aktivního panelu.
    private func updateChrome() {
        for panel in [leftPanel, rightPanel] {
            let panelView = view(of: panel)
            panelView.directoryLine.path = panel.displayPath
            // Úprava cesty pracuje s cestou ve VFS (u archivu a serveru se
            // liší od zobrazeného textu s popiskem).
            panelView.directoryLine.editablePath = panel.location.path
            panelView.infoLine.text = infoText(for: panel)
        }
        syncTerminalDirectory()
        window?.title = "MicroCommander – \(activePanel.displayPath)"
    }

    /// Volné místo na řádku adresáře (jen lokální disk).
    /// Zobrazí místo k dispozici jako macOS (včetně uvolnitelného – lokální
    /// snapshoty Time Machine, cache…) a v závorce místo volné hned (statfs).
    private func updateFreeSpace(_ panel: PanelController) {
        let location = panel.location
        var text = ""
        var toolTip: String?
        if location.vfs.kind == SAL_VFS_LOCAL, let free = location.vfs.freeSpace(location.path) {
            let immediate = UInt64(free)
            // Hodnota „pro důležité použití“ započítá i místo, které systém
            // umí uvolnit; nelze-li ji zjistit (0 / chyba) nebo není větší
            // než volné místo, ukáže se jen volné místo jako dřív.
            let available = (try? URL(fileURLWithPath: location.path)
                .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                .volumeAvailableCapacityForImportantUsage)
                .map { UInt64(max($0, 0)) } ?? 0
            let immediateText = formatSize(immediate)
            if available > immediate {
                let availableText = formatSize(available)
                text = "\(availableText) (\(immediateText))"
                toolTip = tr("K dispozici %@ včetně místa, které macOS umí uvolnit "
                    + "(lokální snapshoty Time Machine, cache…); volných hned %@.", availableText, immediateText)
            } else {
                text = tr("%@ volných", immediateText)
            }
        }
        let directoryLine = view(of: panel).directoryLine
        directoryLine.freeSpace = text
        directoryLine.freeSpaceToolTip = toolTip
    }

    /// Text informačního řádku: rychlé hledání, souhrn označení, nebo položka pod kurzorem.
    private func infoText(for panel: PanelController) -> String {
        if panel.isLoading {
            return tr("Načítám…")
        }
        if let search = panel.quickSearch {
            return tr("Rychlé hledání: %@", search)
        }
        let marked = panel.markedItems
        if !marked.isEmpty {
            // Odkaz na adresář se počítá jako soubor (vlastní velikost odkazu).
            let dirs = marked.filter(\.isRealDir).count
            let files = marked.count - dirs
            let size = marked.filter { !$0.isRealDir }.reduce(UInt64(0)) { $0 + $1.size }
            return tr("Označeno: %@ B v %@ souborech a %@ adresářích", formatExactSize(size), String(files), String(dirs))
        }
        guard let row = panel.currentRow else {
            return tr("Prázdný adresář")
        }
        if row.isParent {
            // Počty jen viditelných položek (jeden průchod); skryté zvlášť.
            var visibleCount = 0
            var dirs = 0
            for entry in panel.rows where !entry.isParent {
                visibleCount += 1
                if entry.item.isDir { dirs += 1 }
            }
            let hiddenCount = panel.items.count - visibleCount
            let hiddenText = hiddenCount > 0 ? tr(" (skryto %@)", String(hiddenCount)) : ""
            return tr("..: nadřazený adresář • %@ souborů, %@ adresářů%@", String(visibleCount - dirs), String(dirs), hiddenText)
        }
        let item = row.item
        let size = item.isDir ? panel.dirSize(of: item).map(formatExactSize) ?? "DIR" : formatExactSize(item.size)
        var parts = ["\(item.name): \(size)", "\(formatDay(item.mtime)) \(formatTime(item.mtime))"]
        if item.isReadonly || item.isHidden || item.isLink || item.isEncrypted {
            parts.append([item.isReadonly ? "R" : "", item.isHidden ? "H" : "", item.isLink ? "L" : "",
                          item.isEncrypted ? "E" : ""].joined())
        }
        // Šifrování položky archivu i souboru .zip (metoda, případně poměr souborů).
        if let encryption = panel.encryptionInfo(for: item) {
            parts.append(encryption.statusText)
        }
        return parts.joined(separator: ", ")
    }

    // MARK: - PanelDelegate

    func panelDidReload(_ panel: PanelController) {
        updateFreeSpace(panel)
        updateChrome()
    }

    func panelStateChanged(_ panel: PanelController) {
        updateChrome()
    }

    func panelWantsActivation(_ panel: PanelController) {
        if activePanel !== panel || !isPanelResponder(window?.firstResponder) {
            activate(panel)
        }
    }

    /// Chyba výpisu: hlášení a návrat zpět (nebo nahoru), aby panel nezůstal prázdný.
    func panel(_ panel: PanelController, failedWithPath path: String, error: Error) {
        showAlert(title: tr("Nelze otevřít adresář"), text: "\(path)\n\n\(error.localizedDescription)")
        if panel.canGoUp {
            panel.goUp()
        }
    }

    // MARK: - Vstup z panelu (klávesy, myš)

    /// Klávesy v panelu podle Salamandera (s macOS ekvivalenty ⌘ pro Ctrl).
    func panelView(_ view: PanelView, keyDown event: NSEvent) -> Bool {
        let panel = view.panel
        let flags = event.modifierFlags.intersection([.shift, .control, .option, .command])

        // Zkratky příkazů (Nastavení › Klávesnice) mají přednost před pevnými
        // klávesami níže. Normálně je vyřídí už monitor kláves okna; tady jako
        // záložní cesta pro klávesy předané panelu jinak (kontrola kláves bez okna).
        if let command = command(forKey: event) {
            perform(command)
            return true
        }

        // Home/End podle znaku klávesy (ne jen kódu): přemapované a externí klávesnice,
        // Karabiner či vzdálená plocha mohou poslat znak Home/End s jiným kódem klávesy.
        // ⇧⌘← / ⇧⌘→ označí rozsah ke začátku/konci (⌘← / ⌘→ bez ⇧ jsou v Nastavení).
        if let scalar = event.charactersIgnoringModifiers?.unicodeScalars.first.map({ Int($0.value) }) {
            let extendsWithCommand = flags == [.command, .shift]
            let isHome = scalar == NSHomeFunctionKey || scalar == 0xF73A /* NSBeginOfLineFunctionKey */
                || (scalar == NSLeftArrowFunctionKey && extendsWithCommand)
            let isEnd = scalar == NSEndFunctionKey || scalar == 0xF73B /* NSEndOfLineFunctionKey */
                || (scalar == NSRightArrowFunctionKey && extendsWithCommand)
            if isHome || isEnd {
                view.moveCursorToEdge(first: isHome, extend: flags.contains(.shift))
                return true
            }
        }

        switch event.keyCode {
        case KeyCode.up:
            if panel.quickSearch != nil, flags.isEmpty { panel.quickSearchNext(forward: false); return true }
            moveCursor(view, key: .up, flags: flags)
            return true
        case KeyCode.down:
            if panel.quickSearch != nil, flags.isEmpty { panel.quickSearchNext(forward: true); return true }
            moveCursor(view, key: .down, flags: flags)
            return true
        case KeyCode.pageUp:
            moveCursor(view, key: .pageUp, flags: flags)
            return true
        case KeyCode.pageDown:
            moveCursor(view, key: .pageDown, flags: flags)
            return true
        case KeyCode.home:
            // Home / fn+← – první položka; ⇧Home označí rozsah ke začátku.
            view.moveCursorToEdge(first: true, extend: flags.contains(.shift))
            return true
        case KeyCode.end:
            // End / fn+→ – poslední položka; ⇧End označí rozsah ke konci.
            view.moveCursorToEdge(first: false, extend: flags.contains(.shift))
            return true
        case KeyCode.left:
            // Pohyb podle režimu (v Podrobném nic); ⌥← / ⌘← jsou příkazy z Nastavení.
            moveCursor(view, key: .left, flags: flags)
            return true
        case KeyCode.right:
            moveCursor(view, key: .right, flags: flags)
            return true
        case KeyCode.returnKey, KeyCode.enter:
            // ⌘↩ (spustit systémově) je příkaz z Nastavení.
            panel.endQuickSearch()
            openRow(panel.cursor, in: panel)
            return true
        case KeyCode.backspace:
            // ⌫ nadřazený adresář, ⇧⌫ kořen (⌃⌫ a ⌘⌫ jsou příkazy z Nastavení).
            if panel.quickSearch != nil { panel.quickSearchBackspace(); return true }
            if flags.contains(.shift) { panel.goRoot(); return true }
            panel.goUp()
            return true
        case KeyCode.escape:
            if panel.quickSearch != nil { panel.endQuickSearch(); return true }
            // Escape smaže text rozepsaný na řádku terminálu.
            terminalPane.clearInput()
            return true
        case KeyCode.space where flags.isEmpty && panel.quickSearch == nil:
            // Mezerník: označit položku a posunout kurzor (Insert je příkaz z Nastavení).
            perform(.toggleMark)
            return true
        default:
            break
        }

        // Tisknutelné znaky bez modifikátorů: rychlé hledání (Quick Search).
        if flags.subtracting(.shift).isEmpty, let typed = event.characters, !typed.isEmpty,
           typed.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0.value < 0xF700 }) {
            if typed == " " && panel.quickSearch == nil { return true }
            panel.quickSearchType(typed)
            return true
        }
        return false
    }

    /// Pohyb kurzoru směrovou klávesou podle rozvržení režimu zobrazení.
    /// ⇧↑/⇧↓ přepnou označení položky (jako Insert), ⇧ u větších skoků označí rozsah.
    private func moveCursor(_ view: PanelView, key: NavigationKey, flags: NSEvent.ModifierFlags) {
        let panel = view.panel
        panel.endQuickSearch()
        guard let target = view.target(from: panel.cursor, key: key) else { return }
        let clamped = max(0, min(target, panel.rows.count - 1))
        if flags.contains(.shift) {
            if key == .up || key == .down {
                panel.toggleMark(row: panel.cursor)
            } else {
                panel.setMarkRange(from: panel.cursor, to: clamped, true)
            }
        }
        panel.setCursor(clamped)
    }

    /// Je responder tabulkou nebo mřížkou některého panelu?
    private func isPanelResponder(_ responder: NSResponder?) -> Bool {
        responder is SalTableView || responder is FileGridView
    }

    /// Nastaví režim zobrazení panelu a uloží ho (pro levou/pravou stranu zvlášť).
    func setViewMode(_ mode: ViewMode, for panel: PanelController) {
        view(of: panel).viewMode = mode
        saveViewModes()
        updateChrome()
    }

    /// Uloží režimy zobrazení obou stran do UserDefaults.
    private func saveViewModes() {
        UserDefaults.standard.set(leftView.viewMode.rawValue, forKey: "viewModeLeft")
        UserDefaults.standard.set(rightView.viewMode.rawValue, forKey: "viewModeRight")
    }

    /// Menu režimů zobrazení pro aktivní panel (tlačítko lišty, kontextové menu).
    func viewModeMenu() -> NSMenu {
        let menu = NSMenu()
        let current = view(of: activePanel).viewMode
        for mode in ViewMode.allCases {
            // Zkratka režimu podle Nastavení › Klávesnice (výchozí ⌥1–⌥6).
            let shortcut = Command.allCases.first { $0.viewMode == mode }.flatMap(KeyBindings.menuShortcut(for:))
            let item = NSMenuItem(title: mode.title, action: #selector(viewModeSelected(_:)), keyEquivalent: shortcut?.menuKey ?? "")
            item.keyEquivalentModifierMask = shortcut?.menuModifiers ?? []
            item.tag = mode.rawValue
            item.state = mode == current ? .on : .off
            item.target = self
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let hidden = NSMenuItem(title: tr("Zobrazovat skryté soubory"), action: #selector(menuCommand(_:)), keyEquivalent: "")
        hidden.tag = MainWindowController.menuCommandIndex(.toggleHidden)
        hidden.state = showHiddenFiles ? .on : .off
        hidden.target = self
        menu.addItem(hidden)
        return menu
    }

    @objc func viewModeSelected(_ sender: NSMenuItem) {
        guard let mode = ViewMode(rawValue: sender.tag) else { return }
        setViewMode(mode, for: activePanel)
    }

    // MARK: - Skryté soubory

    /// Zobrazovat skryté soubory (tečka na začátku, příznak UF_HIDDEN) – volba
    /// společná pro oba panely všech oken (Settings.showHiddenFiles).
    var showHiddenFiles: Bool { Settings.showHiddenFiles }

    /// Přepne zobrazení skrytých souborů; okna se o změně dozvědí oznámením.
    func toggleHiddenFiles() {
        Settings.showHiddenFiles.toggle()
    }

    /// Použije volbu skrytých souborů v obou panelech a na tlačítku lišty
    /// (výpis panelu se přestaví jen při změně).
    /// - Returns: true, pokud se zobrazení některého panelu změnilo
    @discardableResult
    private func applyHiddenFiles() -> Bool {
        let show = Settings.showHiddenFiles
        var changed = false
        for panel in [leftPanel, rightPanel] where panel.showHidden != show {
            panel.showHidden = show
            changed = true
        }
        topBar.setSymbol(show ? "eye" : "eye.slash", for: .toggleHidden)
        return changed
    }

    func panelView(_ view: PanelView, openRow row: Int) {
        openRow(row, in: view.panel)
    }

    /// Kontextové menu panelu (operace nad položkami).
    func panelView(_ view: PanelView, menuForRow row: Int) -> NSMenu? {
        let menu = NSMenu()
        // „Otevřít“ = Enter na položce (není to příkaz z Command).
        let open = NSMenuItem(title: tr("Otevřít"), action: #selector(contextOpen(_:)), keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        menu.addItem(.separator())
        let entries: [Command?] = [
            .view, .edit, nil, .clipboardCopy, .clipboardCut, .clipboardPaste, nil,
            .copy, .move, .duplicate, .rename, .delete, .deletePermanent, nil,
            .pack, .unpack, .calcSize, nil, .changeAttributes, .permissions, .properties,
        ]
        for entry in entries {
            guard let entry else {
                menu.addItem(.separator())
                continue
            }
            menu.addItem(contextMenuItem(entry))
        }
        // Režim zobrazení jako podmenu (⌥1–⌥6).
        menu.addItem(.separator())
        let modes = NSMenuItem(title: tr("Zobrazení"), action: nil, keyEquivalent: "")
        modes.submenu = viewModeMenu()
        menu.addItem(modes)
        // Zobrazit ve Finderu (stejný příkaz jako ⇧F3) a cesta do schránky – jen
        // s cestou na disku. Na „..“ (a v prázdném adresáři) platí obojí pro
        // adresář panelu; v archivu Finder ukáže soubor archivu, cesta se nenabízí.
        let panel = view.panel
        let localPath = panel.currentItem.flatMap { panel.localPath(of: $0.name) } ?? panel.localDirectory
        if panel.nearestLocalPath != nil {
            menu.addItem(.separator())
            menu.addItem(contextMenuItem(.revealInFinder))
        }
        if let path = localPath {
            let copyPath = NSMenuItem(title: tr("Kopírovat cestu"), action: #selector(copyPathToPasteboard(_:)), keyEquivalent: "")
            copyPath.representedObject = path
            copyPath.target = self
            menu.addItem(copyPath)
        }
        return menu
    }

    /// Položka kontextového menu pro příkaz: název se zkratkou podle
    /// Nastavení › Klávesnice, provede ho menuCommand(_:).
    /// - Parameter command: příkaz položky
    private func contextMenuItem(_ command: Command) -> NSMenuItem {
        let title = KeyBindings.shortcuts(for: command).first.map { "\(command.title) (\($0.display))" } ?? command.title
        let item = NSMenuItem(title: title, action: #selector(menuCommand(_:)), keyEquivalent: "")
        item.tag = MainWindowController.menuCommandIndex(command)
        item.target = self
        return item
    }

    /// Akce položky nabídky disků.
    enum DriveChoice {
        case place(Place)
        case manageServers
        case manageNetwork
        case editPlaces

        /// Místo (nil u pevných položek na konci nabídky).
        var place: Place? {
            if case .place(let place) = self { return place }
            return nil
        }
    }

    /// Položky nabídky disků: zobrazená místa (disky, vlastní adresáře, servery,
    /// sdílené složky) ve společném pořadí, na konci správa serverů, síť
    /// a úprava nabídky. Sdílí
    /// nabídka i self-test.
    static func driveChooserItems() -> [(entry: DriveChooser.Entry, choice: DriveChoice)] {
        // Cestu ukážeme jen tam, kde se liší od názvu (kořen „/“ by byl dvakrát).
        // Zkratka ⌘0–⌘9 se připojí k popisu položky.
        let shortcuts = PlaceStore.shortcuts
        var items = PlaceStore.visiblePlaces().map { place in
            let path = place.title == place.detail ? "" : place.detail
            let shortcut = shortcuts[place.key].map(PlaceStore.shortcutLabel) ?? ""
            let detail = [path, shortcut].filter { !$0.isEmpty }.joined(separator: "   ")
            return (entry: DriveChooser.Entry(title: place.title, detail: detail, icon: place.icon),
                    choice: DriveChoice.place(place))
        }
        // Pevné položky na konci: název, symbol, akce.
        let fixed: [(String, String, DriveChoice)] = [
            (tr("FTP/SFTP servery…"), "network", .manageServers),
            (tr("Síť…"), NetworkShare.symbolName, .manageNetwork),
            (tr("Upravit nabídku disků…"), "slider.horizontal.3", .editPlaces),
        ]
        for (title, symbol, choice) in fixed {
            items.append((entry: DriveChooser.Entry(title: title, detail: "",
                                                    icon: NSImage(systemSymbolName: symbol, accessibilityDescription: nil)),
                          choice: choice))
        }
        return items
    }

    /// Přesouvatelné položky nabídky: všechna místa (bez omezení mezi typy),
    /// pevné zůstávají jen položky na konci (servery, síť, úprava nabídky).
    static func driveChooserGroups(_ items: [(entry: DriveChooser.Entry, choice: DriveChoice)]) -> [Range<Int>] {
        [0..<items.compactMap(\.choice.place).count]
    }

    func panelView(_ view: PanelView, perform command: Command) {
        activate(view.panel)
        perform(command)
    }

    /// Soubory přetažené z jiné aplikace nebo z jiného panelu: okno do popředí (průběh a dotazy mají
    /// být vidět), cílový panel se stane aktivním a soubory se vloží do jeho adresáře,
    /// nebo do podadresáře, na který se pustily.
    func panelView(_ view: PanelView, dropFiles paths: [String], into directory: String, move: Bool) {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        activate(view.panel)
        importFiles(paths, into: view.panel, directory: directory, move: move)
    }

    /// Nabídka disků pro panel (⌥F1/⌥F2, tlačítko disku). Výchozí řádek = místo,
    /// na kterém panel právě je; místa lze přesouvat (šipky v řádku, ⌥↑/⌥↓).
    func panelViewShowDriveChooser(_ view: PanelView, anchor: NSView) {
        let panel = view.panel
        // Položky se při přesunu v nabídce prohazují – výběr pak odpovídá novému pořadí.
        var items = MainWindowController.driveChooserItems()
        let places = items.compactMap(\.choice.place)
        let chooser = DriveChooser.show(entries: items.map(\.entry), selected: currentPlaceIndex(places, panel: panel),
                                        movableGroups: MainWindowController.driveChooserGroups(items),
                                        below: anchor) { [weak self] index in
            guard let self else { return }
            self.activate(panel)
            switch items[index].choice {
            case .place(let place): self.open(place, in: panel)
            case .manageServers: ConnectWindowController.show(parent: self, panel: panel)
            case .manageNetwork: NetworkWindowController.show(parent: self, panel: panel)
            case .editPlaces: PlacesWindowController.show(parent: self)
            }
        }
        chooser.onMove = { from, to in
            items.swapAt(from, to)
            // Prohození v celkovém pořadí míst (skrytá místa zůstávají na svém místě).
            if let first = items[from].choice.place, let second = items[to].choice.place {
                PlaceStore.swap(first.key, second.key)
            }
        }
    }

    /// Otevře místo v panelu: disk/adresář jako cestu, server a sdílenou složku připojí.
    func open(_ place: Place, in panel: PanelController) {
        switch place.kind {
        case .drive, .folder: openDrive(place.detail, in: panel)
        case .server(let server): connect(server: server, in: panel)
        case .network(let share, mountPath: let mountPath?): open(share: share, mountedAt: mountPath, in: panel)
        case .network(let share, mountPath: nil): connect(share: share, in: panel)
        }
    }

    /// Index místa, pod které patří aktuální cesta panelu (nejdelší shodný prefix
    /// cesty disku nebo adresáře); vzdálený panel → 0.
    private func currentPlaceIndex(_ places: [Place], panel: PanelController) -> Int {
        guard let path = panel.location.vfs.realPath(panel.location.path) else { return 0 }
        var best = 0
        var bestLength = -1
        for (index, place) in places.enumerated() {
            guard let placePath = place.path else { continue }
            let prefix = placePath == "/" ? "/" : placePath + "/"
            if (path == placePath || path.hasPrefix(prefix)) && placePath.count > bestLength {
                best = index
                bestLength = placePath.count
            }
        }
        return best
    }

    @objc private func contextOpen(_ sender: Any?) {
        openRow(activePanel.cursor, in: activePanel)
    }

    /// Co ukáže Zobrazit ve Finderu pro panel.
    enum FinderTarget {
        /// Vybrat tyto soubory/adresáře v okně Finderu.
        case select([String])
        /// Otevřít adresář v okně Finderu.
        case open(String)
    }

    /// Cíl příkazu Zobrazit ve Finderu: označené položky, jinak položka pod
    /// kurzorem; na „..“ (a v prázdném adresáři) adresář panelu. V archivu se
    /// ukáže soubor archivu na disku, na FTP/SFTP nic (nil).
    /// - Parameter panel: panel, jehož položky se mají ukázat
    func finderTarget(of panel: PanelController) -> FinderTarget? {
        // Lokální disk: položky pro operaci (realPath je nil mimo lokální VFS).
        let paths = panel.operationItems.compactMap { panel.localPath(of: $0.name) }
        if !paths.isEmpty { return .select(paths) }
        if let directory = panel.localDirectory { return .open(directory) }
        // Archiv (i zanořený): soubor archivu v nejbližší lokální nadřazené lokaci.
        for parent in panel.parentLocations.reversed() {
            if let directory = parent.location.vfs.realPath(parent.location.path) {
                return .select([joinPath(directory, parent.focus)])
            }
        }
        return nil
    }

    /// ⇧F3 – Zobrazit ve Finderu (Shift+F3 Salamandera otevírá aktivní složku
    /// v Exploreru); na Macu se položky navíc ve Finderu rovnou vyberou.
    private func commandRevealInFinder() {
        switch finderTarget(of: activePanel) {
        case .select(let paths):
            NSWorkspace.shared.activateFileViewerSelecting(paths.map { URL(fileURLWithPath: $0) })
        case .open(let directory):
            // selectFile bez souboru jen otevře okno adresáře (balíček .app nespustí).
            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: directory)
        case nil:
            NSSound.beep()
        }
    }

    @objc private func copyPathToPasteboard(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        copyTextToPasteboard(path)
    }

    /// Ukáže položku v panelu (Ukázat v okně Hledat): aktivní panel přejde do
    /// jejího adresáře a kurzor na ni. Lokální položky jdou do aktivního panelu,
    /// položky archivu/FTP do panelu, který má daný VFS otevřený.
    /// Položku archivu, který žádný panel otevřený nemá, ukáže aktivní panel
    /// – vstoupí do archivu, je-li známá cesta jeho souboru na disku.
    /// - Parameters:
    ///   - vfs: souborový systém položky
    ///   - path: VFS cesta položky
    ///   - archivePath: `vfs` je archiv otevřený z tohoto souboru na disku
    ///     (nález okna Hledat s volbou Hledat v archivech)
    func showItem(vfs: Vfs, path: String, archivePath: String? = nil) {
        let dir = parentPath(path)
        let name = lastComponent(path)
        if vfs.kind == SAL_VFS_LOCAL, let localDir = vfs.realPath(dir) {
            let panel = activePanel
            if panel.location.vfs === Vfs.localDisk {
                panel.changePath(localDir, focus: name)
            } else {
                // Z archivu nebo serveru zpět na disk (zanoření se zavře).
                panel.navigate(Location(vfs: Vfs.localDisk, path: localDir), select: name)
            }
            activate(panel)
        } else if let panel = [activePanel, leftPanel, rightPanel].first(where: { $0.location.vfs === vfs }) {
            panel.changePath(dir, focus: name)
            activate(panel)
        } else if let archivePath {
            activePanel.showArchiveItem(vfs, archivePath: archivePath, path: path)
            activate(activePanel)
        } else {
            NSSound.beep()
            return
        }
        window?.makeKeyAndOrderFront(nil)
    }

    /// Znovu načte oba panely (po změnách z okna Hledat).
    func reloadPanels() {
        leftPanel.reload()
        rightPanel.reload()
    }

    /// Otevře lokální svazek v panelu (na lokálním disku jen změní cestu).
    func openDrive(_ path: String, in panel: PanelController?) {
        guard let panel else { return }
        if panel.location.vfs === Vfs.localDisk {
            panel.changePath(path)
        } else {
            // Z archivu nebo serveru zpět na disk (zanoření se zavře).
            panel.navigate(Location(vfs: Vfs.localDisk, path: path))
        }
        activate(panel)
    }

    // MARK: - Otevírání položek

    /// Enter/dvojklik: adresář otevřít, archiv otevřít jako panel, soubor spustit.
    func openRow(_ row: Int, in panel: PanelController) {
        guard row >= 0, row < panel.rows.count else { return }
        let entry = panel.rows[row]
        if entry.isParent {
            panel.goUp()
            return
        }
        let item = entry.item
        if item.isDir {
            panel.changePath(joinPath(panel.location.path, item.name))
            return
        }
        // Spustitelný shell skript na lokálním disku: spustit ve vestavěném
        // terminálu v adresáři panelu (⌘Enter ho naopak otevře podle přípony).
        if let path = panel.localPath(of: item.name), isShellScript(atPath: path) {
            runInTerminal("./" + shellQuote(item.name), in: parentPath(path))
            return
        }
        // Archiv, o kterém kontrola na pozadí už ví, že nejde přečíst: popis problému
        // (u ZIPu s nabídkou) hned, bez opakovaného (u velkého archivu pomalého) parsování.
        if let info = panel.encryptionInfo(for: item), let problem = info.problem, let path = panel.localPath(of: item.name) {
            reportUnreadableArchive(path: path, name: item.name, problem: problem, isZip: info.archiveKind == SAL_VFS_ZIP)
            return
        }
        withLocalFile(item, in: panel) { [weak self] path in
            guard let self else { return }
            do {
                switch try self.openArchiveAskingPassword(path: path, name: item.name) {
                case .archive(let archive):
                    panel.navigate(Location(vfs: archive, path: "/"), nested: true, focus: item.name)
                case .notArchive:
                    NSWorkspace.shared.open(URL(fileURLWithPath: path))
                case .cancelled:
                    break
                }
            } catch {
                // Archiv, který jádro nepřečte, se nepředá potichu jiné aplikaci
                // (Archivní nástroj by rozbaloval bez dotazu a neviditelně).
                self.reportUnreadableArchive(path: path, name: item.name, problem: error.localizedDescription)
            }
        }
    }

    /// Výsledek otevření souboru jako archivu.
    enum ArchiveOpenResult {
        case archive(Vfs)
        /// Soubor archivem není.
        case notArchive
        /// Uživatel zrušil dotaz na heslo.
        case cancelled
    }

    /// Otevře soubor na lokálním disku jako archiv. 7z a RAR se šifrovanými
    /// jmény souborů nejdou bez hesla ani vypsat – dialog se na heslo zeptá
    /// (po chybném heslu znovu) ještě před vstupem do archivu.
    /// - Parameters:
    ///   - path: lokální cesta k souboru
    ///   - name: jméno souboru pro text dotazu
    /// - Throws: chyba archivu, který nejde přečíst (poškozený, nepodporovaný)
    func openArchiveAskingPassword(path: String, name: String) throws -> ArchiveOpenResult {
        var password: String?
        while true {
            do {
                guard let archive = try Vfs.openArchiveChecked(path: path, password: password) else { return .notArchive }
                return .archive(archive)
            } catch let error as CoreError where error.isPasswordRequired || error.isBadPassword {
                let missing = tr("Archiv „%@“ má šifrovaná i jména souborů – bez hesla do něj nejde nahlédnout. Zadejte heslo:", name)
                guard let entered = promptArchivePassword(name: name, wrong: error.isBadPassword, missingText: missing) else {
                    return .cancelled
                }
                password = entered
            }
        }
    }

    /// Archiv, který jádro nepřečte: u ZIPu popis problému s nabídkou rozbalení
    /// nástrojem macOS, u ostatních formátů jen popis problému.
    /// - Parameters:
    ///   - path: lokální cesta k archivu
    ///   - name: jméno archivu pro text
    ///   - problem: popis problému od jádra
    ///   - isZip: je to ZIP (známo ze zjištění na pozadí); nil = rozhodne podpis
    ///     souboru, jinak přípona
    private func reportUnreadableArchive(path: String, name: String, problem: String, isZip: Bool? = nil) {
        if isZip ?? (probeArchive(path: path) == SAL_VFS_ZIP || isZipFileName(name)) {
            offerExternalUnzip(archivePath: path, name: name, problem: problem)
        } else {
            showAlert(title: tr("Archiv nejde otevřít"), text: tr("„%@“ nejde otevřít:\n%@", name, problem))
        }
    }

    /// ZIP, který MicroCommander nepřečte (poškozený, bez ZIP64…): ukáže popis
    /// problému a nabídne rozbalení nástrojem macOS `ditto` (stejný jako
    /// Archivní nástroj) do nové složky. Rozbaluje se ve vestavěném terminálu,
    /// kde je vidět každý rozbalovaný soubor; cíl je v dotazu i v příkazu.
    /// - Parameters:
    ///   - archivePath: lokální cesta k archivu
    ///   - name: jméno archivu pro text dotazu
    ///   - problem: popis problému (od jádra)
    private func offerExternalUnzip(archivePath: String, name: String, problem: String) {
        // Cíl: nová složka pojmenovaná podle archivu v adresáři druhého panelu
        // (je-li na lokálním disku), jinak vedle archivu; obsazené jméno dostane číslo.
        let parent = inactivePanel.localDirectory ?? parentPath(archivePath)
        let base = splitExtension(name).base
        var destination = joinPath(parent, base)
        var index = 2
        while FileManager.default.fileExists(atPath: destination) {
            destination = joinPath(parent, base + " " + String(index))
            index += 1
        }
        let text = tr("„%@“ nejde otevřít:\n%@\n\nMůžete ho zkusit rozbalit nástrojem macOS (ditto, stejně jako Archivní nástroj) do nové složky:\n%@\n\nPrůběh – každý rozbalovaný soubor – uvidíte ve vestavěném terminálu; výsledek zkontrolujte.",
                      name, problem, destination)
        guard ask(title: tr("Archiv nejde otevřít"), text: text, buttons: [tr("Rozbalit v terminálu")]) == 0 else { return }
        runInTerminal("ditto -V -x -k " + shellQuote(archivePath) + " " + shellQuote(destination), in: parent)
    }

    /// ⌘Enter: otevře položku výchozí aplikací macOS bez vstupu dovnitř –
    /// aplikace (.app) se spustí, balíček/adresář se otevře ve Finderu, soubor
    /// (i archiv) ve výchozí aplikaci.
    func launchRow(_ row: Int, in panel: PanelController) {
        guard row >= 0, row < panel.rows.count, !panel.rows[row].isParent else { return }
        let item = panel.rows[row].item
        // Adresář ve vzdáleném VFS nebo archivu rozbalit nejde (extractToTemp bere soubor).
        guard !item.isDir || panel.localPath(of: item.name) != nil else {
            NSSound.beep()
            return
        }
        withLocalFile(item, in: panel) { [weak self] path in
            // Spustitelný skript bez přípony by macOS spustil v Terminalu – otevřít
            // ho v textovém editoru (skript s příponou otevře aplikace podle přípony).
            if splitExtension(item.name).ext.isEmpty, scriptInterpreter(atPath: path) != nil {
                self?.openInEditor(path)
            } else {
                NSWorkspace.shared.open(URL(fileURLWithPath: path))
            }
        }
    }

    /// Zavolá akci s lokální cestou položky: na disku přímo, z archivu / FTP
    /// po rozbalení do dočasného adresáře.
    private func withLocalFile(_ item: Item, in panel: PanelController, action: @escaping (String) -> Void) {
        withLocalFile(item, vfs: panel.location.vfs, dir: panel.location.path, action: action)
    }

    /// Zavolá akci s lokální cestou položky libovolného VFS (i mimo panel –
    /// např. nalezené položky okna Hledat).
    /// - Parameters:
    ///   - item: položka
    ///   - vfs: souborový systém položky
    ///   - dir: adresář položky (VFS cesta)
    ///   - action: akce s lokální cestou
    func withLocalFile(_ item: Item, vfs: Vfs, dir: String, action: @escaping (String) -> Void) {
        if let path = vfs.realPath(joinPath(dir, item.name)) {
            action(path)
        } else {
            extractToTemp(item, vfs: vfs, dir: dir, completion: action)
        }
    }

    /// Zkopíruje položku z nelokálního VFS (adresář `dir`) do dočasného adresáře (s progresem).
    private func extractToTemp(_ item: Item, vfs src: Vfs, dir: String, completion: @escaping (String) -> Void) {
        let tempDir: String
        do {
            tempDir = try TempFiles.makeDirectory()
        } catch {
            showAlert(title: tr("Rozbalení"), text: error.localizedDescription)
            return
        }
        let disk = Vfs.localDisk
        // Šifrovaná položka: heslo se zeptá předem (jen poprvé pro daný archiv).
        if item.isEncrypted, !ensurePassword(src) { return }
        func extract() {
            beginProgress(title: tr("Rozbaluji „%@“", item.name), details: [tr("Z: %@", displayVfsPath(dir, in: src))]) { state in
                try coreCopy(src: src, srcDir: dir, names: [item.name], dst: disk, dstDir: tempDir,
                             overwrite: .overwrite, state: state)
            } completion: { [weak self] result in
                guard let self else { return }
                self.endProgress()
                switch result {
                case .success:
                    completion((tempDir as NSString).appendingPathComponent(item.name))
                case .failure(let error):
                    // Chybné/chybějící heslo: zeptat se znovu a opakovat.
                    if self.askPasswordAfterError(error, vfs: src) {
                        extract()
                    } else {
                        self.showErrorUnlessCancelled(title: tr("Rozbalení"), error)
                    }
                }
            }
        }
        extract()
    }

    // MARK: - Hesla k archivům

    /// Před čtením ze zaheslovaného archivu se zeptá na heslo (pokud ještě nebylo zadáno).
    /// Vrací false, když uživatel dotaz zruší.
    func ensurePassword(_ vfs: Vfs) -> Bool {
        guard vfs.hasEncrypted, vfs.password == nil else { return true }
        return askPassword(for: vfs, wrong: false)
    }

    /// Po chybě „chybí heslo“ / „chybné heslo“ se zeptá znovu; true = opakovat operaci.
    func askPasswordAfterError(_ error: Error, vfs: Vfs) -> Bool {
        guard let error = error as? CoreError, error.isPasswordRequired || error.isBadPassword else { return false }
        return askPassword(for: vfs, wrong: error.isBadPassword)
    }

    /// Dialog s heslem k archivu (zadané heslo platí pro celý otevřený archiv).
    private func askPassword(for vfs: Vfs, wrong: Bool) -> Bool {
        let missing = tr("Archiv „%@“ obsahuje šifrované soubory. Zadejte heslo:", vfs.label)
        guard let password = promptArchivePassword(name: vfs.label, wrong: wrong, missingText: missing) else { return false }
        vfs.setPassword(password)
        return true
    }

    /// Dotaz na heslo k archivu: po chybném hesle s výstrahou, jinak s textem
    /// `missingText` (proč je heslo potřeba).
    /// - Parameters:
    ///   - name: jméno archivu pro text
    ///   - wrong: předchozí heslo bylo chybné
    ///   - missingText: text dotazu, když heslo zatím nebylo zadané
    /// - Returns: zadané heslo, nil = zrušeno
    private func promptArchivePassword(name: String, wrong: Bool, missingText: String) -> String? {
        let text = wrong ? tr("Heslo k archivu „%@“ není správné. Zadejte ho znovu:", name) : missingText
        return askSecretText(title: wrong ? tr("Chybné heslo") : tr("Zaheslovaný archiv"), text: text, warning: wrong)
    }

    /// Modální dotaz na heslo ve stylu Salamandera (skryté pole, Enter = potvrdit,
    /// Escape = zrušit).
    /// - Parameters:
    ///   - title: nadpis dialogu
    ///   - text: vysvětlující text
    ///   - okTitle: popisek potvrzovacího tlačítka
    ///   - warning: výstražná ikona (chybné heslo), jinak ikona aplikace
    /// - Returns: zadané heslo, nil = zrušeno
    func askSecretText(title: String, text: String, okTitle: String = "OK", warning: Bool = false) -> String? {
        let dialog = PromptDialog(title: title, showsHeading: true, message: text,
                                  icon: warning ? PromptDialog.cautionIcon : NSApp.applicationIconImage,
                                  value: "", secure: true, buttons: [okTitle])
        let response = dialog.run(over: window)
        focusActivePanel()
        return response == 0 ? dialog.text : nil
    }

    // MARK: - Příkazy

    /// Provedení příkazu (z menu, lišt, F-kláves).
    func perform(_ command: Command) {
        // Diagnostika: zapsat spuštěný příkaz a stav panelů (viz KeyLog).
        if KeyLog.enabled {
            KeyLog.note("perform \(command) active=\(activePanel === leftPanel ? "left" : "right") "
                        + "left=\(leftPanel.displayPath) right=\(rightPanel.displayPath) sheet=\(window?.attachedSheet != nil)")
        }
        // Během otevřeného sheetu (progress, dialog) příkazy neběží.
        guard window?.attachedSheet == nil else { return }
        // Příkaz nad panely (menu, tlačítko lišty) při terminálu roztaženém na
        // celé okno: nejdřív zpět k panelům, ať je vidět, s čím příkaz pracuje.
        if terminalPane.isExpanded, !command.worksInFullTerminal {
            setTerminalExpanded(false)
        }
        let panel = activePanel
        switch command {
        case .help: showHelp()
        case .rename: commandRename()
        case .view: commandView()
        case .edit: commandEdit()
        case .newFile: commandNewFile()
        case .copy: runTransfer(move: false)
        case .move: runTransfer(move: true)
        case .duplicate: commandDuplicate()
        case .mkdir: commandMkdir()
        case .changeDir: view(of: panel).directoryLine.beginEditing()
        case .delete: commandDelete(toTrash: true)
        case .deletePermanent: commandDelete(toTrash: false)
        case .terminal: commandTerminal()
        case .terminalFull: setTerminalExpanded(!terminalPane.isExpanded)
        case .terminalNewTab: terminalPane.addTab()
        case .terminalCloseTab: terminalPane.closeCurrentTab()
        case .terminalNextTab: terminalPane.selectAdjacentTab(offset: 1)
        case .terminalPreviousTab: terminalPane.selectAdjacentTab(offset: -1)
        case .newWindow: AppDelegate.shared?.openNewWindow(from: self)
        case .quit: NSApp.terminate(nil)
        case .connect: ConnectWindowController.show(parent: self)
        case .network: NetworkWindowController.show(parent: self)
        case .editPlaces: PlacesWindowController.show(parent: self)
        // Odpojit: zavře archiv / FTP/SFTP, na lokálním disku odpojí síťový svazek.
        case .disconnect:
            if !panel.closeNested() {
                disconnectNetworkVolume(in: panel)
            }
        case .sortName: panel.setSort(.name)
        case .sortExt: panel.setSort(.ext)
        case .sortTime: panel.setSort(.time)
        case .sortSize: panel.setSort(.size)
        case .refresh: panel.reload()
        case .compare: commandCompare()
        case .driveLeft: activate(leftPanel); leftView.showDriveMenu()
        case .driveRight: activate(rightPanel); rightView.showDriveMenu()
        case .driveInfo: commandDriveInfo()
        case .pack: commandPack()
        case .unpack: commandUnpack()
        case .find: FindWindowController.show(owner: self)
        case .calcSize: commandCalcSize()
        case .back: panel.goBack()
        case .forward: panel.goForward()
        case .up: panel.goUp()
        case .root: panel.goRoot()
        case .home: openDrive(NSHomeDirectory(), in: panel)
        case .swap: swapPanels()
        case .sameDir: commandSameDir()
        case .sameDirOther: commandSameDirOther()
        case .toggleHidden: toggleHiddenFiles()
        case .changeAttributes: commandChangeAttributes()
        case .properties: commandShowInfo()
        case .permissions: commandPermissions()
        // Cesta tak, jak ji ukazuje řádek adresáře (u archivu/FTP i s popiskem VFS).
        case .copyDirPath: copyTextToPasteboard(activePanel.displayPath)
        case .revealInFinder: commandRevealInFinder()
        case .openItem: openRow(panel.cursor, in: panel)
        // ⌘↩ spustí položku systémově (aplikaci .app místo vstupu do ní).
        case .launchItem:
            panel.endQuickSearch()
            launchRow(panel.cursor, in: panel)
        case .firstItem: view(of: panel).moveCursorToEdge(first: true, extend: false)
        case .lastItem: view(of: panel).moveCursorToEdge(first: false, extend: false)
        // Označit položku a posunout kurzor (mezerník, Insert z Windows).
        case .toggleMark:
            panel.toggleMark(row: panel.cursor)
            panel.setCursor(panel.cursor + 1)
        // ⌃[ / ⌃] – cesta levého/pravého panelu na řádek terminálu a fokus do něj.
        case .insertLeftPath: insertIntoTerminal(leftPanel.displayPath)
        case .insertRightPath: insertIntoTerminal(rightPanel.displayPath)
        // Přepínání fokusu mezi panelem a řádkem terminálu.
        case .toggleTerminalFocus:
            if terminalPane.hasFocus { focusActivePanel() } else { terminalPane.focus() }
        case .insertNameToTerminal: insertCurrentItemIntoTerminal()
        // Záložka terminálu podle čísla; neexistující jen pípne.
        case .terminalTab1, .terminalTab2, .terminalTab3, .terminalTab4, .terminalTab5,
             .terminalTab6, .terminalTab7, .terminalTab8, .terminalTab9:
            if let number = command.terminalTabNumber, !terminalPane.selectTab(number: number) { NSSound.beep() }
        case .clipboardCopy: commandClipboardCopy(cut: false)
        case .clipboardCut: commandClipboardCopy(cut: true)
        case .clipboardPaste: commandClipboardPaste()
        case .viewMenu: showViewModeMenu()
        case .viewBrief, .viewDetailed, .viewIcons, .viewThumbnails, .viewTiles, .viewTypes:
            if let mode = command.viewMode { setViewMode(mode, for: panel) }
        case .selectMask: commandMarkByMask(select: true)
        case .unselectMask: commandMarkByMask(select: false)
        // Invertovat označení: adresáře podle stejné volby jako Označit vše (⌘A).
        case .invertMarks: panel.invertMarks(includeDirs: Settings.markingIncludesDirs)
        // ⌘A / Označit vše: opakovaně přepíná označit vše ↔ zrušit označení;
        // adresáře podle Nastavení.
        case .selectAll: panel.toggleMarkAll(includeDirs: Settings.markingIncludesDirs)
        case .unselectAll: panel.markAll(false)
        }
    }

    /// F5/F6 – kopírování/přesun do protějšího panelu (cíl lze v dialogu upravit).
    private func runTransfer(move: Bool) {
        let source = activePanel
        let target = inactivePanel
        let items = source.operationItems
        guard !items.isEmpty else { return }
        let verb = move ? tr("Přesun") : tr("Kopírování")
        if move && !source.location.vfs.writable {
            showAlert(title: verb, text: tr("Zdrojový souborový systém je jen pro čtení."))
            return
        }
        guard target.location.vfs.writable else {
            showAlert(title: verb, text: tr("Cílový souborový systém (%@) je jen pro čtení.", target.location.vfs.label))
            return
        }

        // Dialog s cílem jako v Salamanderu („Kopírovat 3 soubory do:“).
        let what = describeItems(items)
        let actionTitle = move ? tr("Přesunout") : tr("Kopírovat")
        guard let typed = promptText(title: actionTitle,
                                     message: move ? tr("Přesunout %@ do:", what) : tr("Kopírovat %@ do:", what),
                                     value: target.location.path, okTitle: actionTitle) else { return }
        let dst = target.location.vfs
        let dstPath = resolveTypedPath(typed, in: target.location)
        var dstDir = dstPath
        // Jméno položky v cíli, když se přenáší pod novým jménem (nil = původní jméno).
        var dstName: String?
        if !dst.isDir(dstPath) {
            // Jediná položka a cíl, který není adresářem (neexistuje, nebo je to
            // soubor) v existujícím adresáři: přenos pod novým jménem jako
            // v Salamanderu. Koncové lomítko si výslovně žádá adresář. Adresář
            // panelu existuje (právě je vypsaný) – u serveru se tak ušetří dotaz.
            let parent = parentPath(dstPath)
            if items.count == 1, !typed.hasSuffix("/"),
               parent == target.location.path || dst.isDir(parent) {
                dstDir = parent
                dstName = lastComponent(dstPath)
            } else {
                // Jinak se nabídne vytvoření cílového adresáře.
                guard confirm(title: verb, text: tr("Cílový adresář %@ neexistuje. Vytvořit?", dstPath), okTitle: tr("Vytvořit")) else { return }
                do {
                    try createDirectories(dst, dstPath)
                } catch {
                    showAlert(title: verb, text: error.localizedDescription)
                    return
                }
            }
        }

        let names = items.map(\.name)
        let src = source.location.vfs
        let srcDir = source.location.path
        // Zaheslovaný archiv: heslo předem (adresáře mohou obsahovat šifrované soubory).
        if items.contains(where: { $0.isEncrypted || $0.isDir }), !ensurePassword(src) { return }

        // Při konfliktu (Ask) se zeptá a operaci spustí znovu s režimem přepsání/přeskočení.
        func transfer(_ mode: OverwriteMode) {
            beginProgress(title: move ? tr("Přesun %@", what) : tr("Kopírování %@", what),
                          details: [tr("Z: %@", source.displayPath), tr("Do: %@", target.displayPath(for: dstPath))]) { state in
                try coreTransfer(move: move, src: src, srcDir: srcDir, names: names, dst: dst, dstDir: dstDir,
                                 dstNames: dstName.map { [$0] }, overwrite: mode, state: state)
            } completion: { [weak self] result in
                guard let self else { return }
                self.endProgress()
                if case .failure(let error) = result, (error as? CoreError)?.isExistsConflict == true, mode == .ask {
                    if let choice = self.askOverwrite() {
                        transfer(choice)
                    }
                    return
                }
                // Chybné/chybějící heslo k archivu: zeptat se a opakovat se stejným režimem.
                if case .failure(let error) = result, self.askPasswordAfterError(error, vfs: src) {
                    transfer(mode)
                    return
                }
                if case .failure(let error) = result {
                    self.showErrorUnlessCancelled(title: verb, error)
                } else {
                    // Po úspěchu se označení zruší (jako Salamander).
                    source.markAll(false)
                }
                source.reload()
                target.reload()
            }
        }
        transfer(.ask)
    }

    // MARK: - Schránka souborů a přetažení do panelu

    /// Cesty položek aktivního panelu pro schránku: označené, jinak položka pod
    /// kurzorem; jen z lokálního disku (položky archivu a serveru cestu nemají).
    private var clipboardSourcePaths: [String] {
        let panel = activePanel
        return panel.operationItems.compactMap { panel.localPath(of: $0.name) }
    }

    /// ⌘C / ⌘X – soubory do systémové schránky (vložit je lze v panelu i ve Finderu).
    /// - Parameter cut: vyjmout – vložení v panelu soubory přesune
    private func commandClipboardCopy(cut: Bool) {
        let paths = clipboardSourcePaths
        guard !paths.isEmpty else {
            NSSound.beep()
            return
        }
        FileClipboard.write(paths: paths, cut: cut)
    }

    /// ⌘V – vloží soubory ze schránky do adresáře aktivního panelu: zkopíruje
    /// je, po Vyjmout (⌘X) přesune.
    private func commandClipboardPaste() {
        let paths = FileClipboard.paths()
        guard !paths.isEmpty else {
            NSSound.beep()
            return
        }
        let move = FileClipboard.isCut
        importFiles(paths, into: activePanel, move: move) {
            // Přesunuté soubory už na původním místě nejsou – schránka se vyprázdní.
            if move { NSPasteboard.general.clearContents() }
        }
    }

    /// Vloží soubory a adresáře z lokálního disku do adresáře panelu (⌘V ze
    /// schránky, přetažení z jiné aplikace nebo z jiného panelu). Cíl může být i server; při konfliktu
    /// se zeptá na přepsání. Kopie do adresáře, kde položka už leží, vytvoří
    /// duplikát („jméno kopie“), přesun do téhož adresáře nedělá nic.
    /// - Parameters:
    ///   - paths: cesty zdrojových položek na lokálním disku
    ///   - target: panel, do jehož adresáře se vkládá
    ///   - directory: cílový adresář uvnitř VFS panelu (přetažení na podadresář);
    ///     nil = adresář panelu. Kurzor se na vloženou položku postaví, jen když
    ///     je cílem adresář panelu
    ///   - move: přesunout místo kopírování
    ///   - onSuccess: voláno po úspěšném dokončení
    func importFiles(_ paths: [String], into target: PanelController, directory: String? = nil, move: Bool,
                     onSuccess: (() -> Void)? = nil) {
        // Během otevřeného sheetu (progress, dialog) se nevkládá.
        guard window?.attachedSheet == nil else {
            NSSound.beep()
            return
        }
        let verb = move ? tr("Přesun") : tr("Kopírování")
        let dst = target.location.vfs
        let dstDir = directory ?? target.location.path
        guard dst.writable else {
            showAlert(title: verb, text: tr("Cílový souborový systém (%@) je jen pro čtení.", dst.label))
            return
        }
        // Jádro přenáší jména z jednoho adresáře – položky se seskupí podle
        // zdrojového adresáře (schránka z okna Hledat jich může mít víc).
        // Položky ležící už v cílovém adresáři jdou zvlášť jako duplikáty.
        // Adresáře se porovnávají bez symbolických odkazů v cestě (/tmp je na
        // disku /private/tmp) – stejně je porovnává jádro.
        func resolved(_ path: String) -> String {
            URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        }
        let localTarget = dst.realPath(dstDir).map(resolved)
        var groups: [(dir: String, names: [String])] = []
        var groupIndex: [String: Int] = [:]
        var duplicates: [String] = []
        for path in paths {
            let dir = parentPath(path)
            if let index = groupIndex[dir] {
                groups[index].names.append(lastComponent(path))
            } else if resolved(dir) == localTarget {
                if !move { duplicates.append(path) }
            } else {
                groupIndex[dir] = groups.count
                groups.append((dir, [lastComponent(path)]))
            }
        }
        let count = groups.reduce(duplicates.count) { $0 + $1.names.count }
        guard count > 0 else { return }
        // Jméno, na které se po vložení postaví kurzor (duplikát dostane nové jméno).
        let focusName = groups.first?.names.first
        let what = describeItems(count: count, name: focusName ?? lastComponent(duplicates[0]))
        let transferItems = move ? coreMove : coreCopy
        // Jen duplikáty (⌘D, ⌘V do téhož adresáře) se v nadpisu jmenují Duplikování.
        let progressTitle = groups.isEmpty ? tr("Duplikování %@", what)
            : move ? tr("Přesun %@", what) : tr("Kopírování %@", what)
        // Zdroj jen u jediného zdrojového adresáře (výběr z Hledat jich může mít víc).
        let sourceDirs = Set(groups.map(\.dir) + duplicates.map(parentPath))
        let details = (sourceDirs.count == 1 ? [tr("Z: %@", sourceDirs.first!)] : []) + [tr("Do: %@", target.displayPath(for: dstDir))]
        // Jméno první kopie (duplikát dostane nové jméno); zapisuje ho pracovní
        // vlákno, čte se až v completion po jeho doběhnutí.
        var firstDuplicate: String?

        // Při konfliktu (Ask) se zeptá a operaci spustí znovu s režimem přepsání/přeskočení.
        func transfer(_ mode: OverwriteMode) {
            beginProgress(title: progressTitle, details: details) { state in
                for group in groups {
                    // Opakovaný přesun: položky přesunuté před konfliktem už ve zdroji nejsou.
                    let names = move && mode != .ask
                        ? group.names.filter { FileManager.default.fileExists(atPath: joinPath(group.dir, $0)) }
                        : group.names
                    guard !names.isEmpty else { continue }
                    try transferItems(.localDisk, group.dir, names, dst, dstDir, mode, state)
                }
                // Duplikáty až nakonec: při opakování po konfliktu nevzniknou dvakrát.
                // Zrušení se kontroluje mezi položkami.
                for path in duplicates {
                    guard !state.isCancelled else { throw CoreError.code(SAL_ERR_CANCELLED, "") }
                    let name = try duplicateLocalItem(atPath: path)
                    if firstDuplicate == nil { firstDuplicate = name }
                }
            } completion: { [weak self] result in
                guard let self else { return }
                self.endProgress()
                switch result {
                case .failure(let error) where mode == .ask && (error as? CoreError)?.isExistsConflict == true:
                    if let choice = self.askOverwrite() {
                        transfer(choice)
                        return
                    }
                    // Dotaz zrušen – panely níže ukážou, co se stihlo přenést.
                case .failure(let error as CoreError) where error.isPermissionDenied:
                    // Odepřený přístup ke zdroji bývá ochrana soukromí macOS (Koš,
                    // Mail, jiné aplikace) – hlášení poradí, kde přístup povolit.
                    self.showAlert(title: verb, text: error.localizedDescription + "\n\n"
                                   + tr("Pokud jde o složku chráněnou systémem macOS "
                                        + "(například Koš), povolte MicroCommander v Nastavení systému › Soukromí "
                                        + "a zabezpečení › Plný přístup k disku."))
                case .failure(let error):
                    self.showErrorUnlessCancelled(title: verb, error)
                case .success:
                    // Kurzor na první vloženou položku (uplatní se při obnovení panelu);
                    // při vložení do jiného adresáře zůstává kurzor, kde byl.
                    if dstDir == target.location.path, let name = focusName ?? firstDuplicate { target.focus(name: name) }
                    onSuccess?()
                }
                self.reloadPanels()
            }
        }
        transfer(.ask)
    }

    /// Vytvoří adresář včetně chybějících rodičů.
    private func createDirectories(_ vfs: Vfs, _ path: String) throws {
        var current = "/"
        for component in path.split(separator: "/") {
            current = joinPath(current, String(component))
            if !vfs.isDir(current) {
                try vfs.mkdir(current)
            }
        }
    }

    /// Dotaz na konflikt existujících cílů.
    private func askOverwrite() -> OverwriteMode? {
        // Index tlačítka: 0 = přepsat, 1 = přeskočit, nil = zrušeno.
        switch ask(title: tr("Cíl už existuje"),
                   text: tr("Některé položky v cíli už existují. Přepsat je, přeskočit, nebo operaci zrušit?"),
                   buttons: [tr("Přepsat vše"), tr("Přeskočit existující")]) {
        case 0: return .overwrite
        case 1: return .skip
        default: return nil
        }
    }

    /// F7 – nový adresář v aktivním panelu (kurzor se na něj postaví).
    private func commandMkdir() {
        let panel = activePanel
        guard panel.location.vfs.writable else {
            showAlert(title: tr("Nový adresář"), text: tr("Souborový systém je jen pro čtení."))
            return
        }
        guard let name = promptText(title: tr("Nový adresář"), message: tr("Jméno nového adresáře:"), value: "",
                                    okTitle: tr("Vytvořit")) else { return }
        do {
            try createDirectories(panel.location.vfs, normalizePath(joinPath(panel.location.path, name)))
            panel.focus(name: name.split(separator: "/").first.map(String.init) ?? name)
            panel.reload()
        } catch {
            showAlert(title: tr("Nový adresář"), text: error.localizedDescription)
        }
    }

    /// F8 / Delete – smazání do koše, ⇧F8 / ⇧Delete – trvalé smazání
    /// (označené položky, jinak položka pod kurzorem).
    /// - Parameter toTrash: přesunout do koše; kde koš není (archiv, FTP/SFTP,
    ///   disk bez koše jako pCloud Drive), maže se trvale – potvrzení to uvede
    private func commandDelete(toTrash: Bool) {
        let panel = activePanel
        let items = panel.operationItems
        guard !items.isEmpty else { return }
        guard panel.location.vfs.writable else {
            showAlert(title: tr("Smazat"), text: tr("Souborový systém je jen pro čtení."))
            return
        }
        let vfs = panel.location.vfs
        let dir = panel.location.path
        let (text, trashDirs) = deleteConfirmation(items: items, vfs: vfs, dirs: [dir], toTrash: toTrash, verb: tr("smazat"))
        guard confirm(title: tr("Smazat"), text: text, okTitle: tr("Smazat")) else { return }
        let useTrash = trashDirs.contains(dir)

        let names = items.map(\.name)
        beginProgress(title: useTrash ? tr("Přesun do koše: %@", describeItems(items)) : tr("Mazání: %@", describeItems(items)),
                      details: [tr("V: %@", panel.displayPath)], unit: .items) { state in
            try coreRemove(vfs: vfs, dir: dir, names: names, useTrash: useTrash, state: state)
        } completion: { [weak self] result in
            self?.endProgress()
            if case .failure(let error) = result {
                self?.showErrorUnlessCancelled(title: tr("Mazání"), error)
            }
            panel.markAll(false)
            self?.leftPanel.reload()
            self?.rightPanel.reload()
        }
    }

    /// ⌥↩ / ⌘I Vlastnosti: jako v Salamanderu systémový dialog vlastností –
    /// na macOS okno Informace z Finderu (Otevřít v aplikaci, Sdílení
    /// a oprávnění, …) pro označené položky, jinak položku pod kurzorem.
    /// Otevírá se systémovou službou Finderu „Show Info“ (bez AppleScriptu a bez
    /// oprávnění k Automatizaci); je-li služba vypnutá, položky se aspoň ukážou
    /// ve Finderu.
    private func commandShowInfo() {
        let panel = activePanel
        let items = panel.operationItems
        guard !items.isEmpty else { return }
        let urls = items.compactMap { panel.localPath(of: $0.name) }.map { URL(fileURLWithPath: $0) }
        guard !urls.isEmpty else {
            showAlert(title: tr("Vlastnosti"), text: tr("Vlastnosti lze zobrazit jen pro položky na lokálním disku."))
            return
        }
        // Každá položka = jedno okno Informace; u velkého výběru se nejdřív zeptat.
        if urls.count > 20, !confirm(title: tr("Vlastnosti"), text: tr("Otevřít %@ oken Informace?", String(urls.count)),
                                     okTitle: tr("Otevřít")) {
            return
        }
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("MicroCommander-ShowInfo"))
        pasteboard.clearContents()
        pasteboard.writeObjects(urls as [NSURL])
        if !NSPerformService("Finder/Show Info", pasteboard) {
            NSWorkspace.shared.activateFileViewerSelecting(urls)
            showAlert(title: tr("Vlastnosti"),
                      text: tr("Služba Finderu „Zobrazit informace“ je vypnutá (Nastavení systému › Klávesnice › Klávesové zkratky › Služby). Položky jsou vybrané ve Finderu – informace zobrazíte stiskem ⌘I."),
                      icon: NSApp.applicationIconImage)
        }
    }

    /// Lokální cesty položek operace aktivního panelu (označené, jinak položka
    /// pod kurzorem); mimo lokální disk ohlásí, že příkaz tam nejde.
    /// - Parameters:
    ///   - title: titulek hlášení
    ///   - message: hlášení, že příkaz jde jen na lokálním disku
    /// - Returns: položky a jejich cesty, nil = není co dělat
    private func localOperationItems(title: String, message: String) -> (items: [Item], paths: [String])? {
        let panel = activePanel
        let items = panel.operationItems
        guard !items.isEmpty else { return nil }
        let paths = items.compactMap { panel.localPath(of: $0.name) }
        guard paths.count == items.count else {
            showAlert(title: title, text: message)
            return nil
        }
        return (items, paths)
    }

    /// Spustí změnu lokálních položek s progress dialogem (Oprávnění, Změnit
    /// atributy); chyby nahlásí a nakonec obnoví panely.
    /// - Parameters:
    ///   - title: titulek hlášení chyb
    ///   - progressTitle: nadpis progress dialogu
    ///   - operation: změna na pozadí
    private func runLocalChange(title: String, progressTitle: String,
                                operation: @escaping (ProgressState) throws -> Void) {
        beginProgress(title: progressTitle, details: [tr("V: %@", activePanel.displayPath)], unit: .items,
                      operation: operation) { [weak self] result in
            guard let self else { return }
            self.endProgress()
            if case .failure(let error) = result {
                self.showErrorUnlessCancelled(title: title, error)
            }
            self.reloadPanels()
        }
    }

    /// ⌃P – vlastní dialog Oprávnění (čtení / zápis / spouštění, zvláštní bity,
    /// skupina, i rekurzivně) pro označené položky, jinak položku pod kurzorem.
    /// Okno Informace z Finderu spouštění nastavit neumí. Jen lokální disk;
    /// symbolické odkazy se přeskakují.
    private func commandPermissions() {
        guard let window,
              case let (items, paths)? = localOperationItems(title: tr("Oprávnění"),
                                                             message: tr("Oprávnění lze měnit jen na lokálním disku."))
        else { return }
        // Výchozí stav dialogu jen z položek, které vlastní práva mají (ne odkazy).
        let infos = paths.compactMap(PermissionInfo.init(path:))
        guard !infos.isEmpty else {
            showAlert(title: tr("Oprávnění"), text: tr("Symbolické odkazy nemají vlastní oprávnění – změňte je u cíle odkazu."))
            return
        }
        let what = describeItems(items)
        PermissionsDialog.run(on: window, itemsDescription: what, infos: infos) { [weak self] changes in
            guard let changes else { return }
            self?.runLocalChange(title: tr("Oprávnění"), progressTitle: tr("Změna oprávnění: %@", what)) { state in
                try applyPermissionChanges(changes, to: paths, state: state)
            }
        }
    }

    /// ⌘D – Duplikovat jako ve Finderu: označené položky (jinak položka pod
    /// kurzorem) se zkopírují do téhož adresáře jako „jméno kopie“, „jméno
    /// kopie 2“… (stejně jako ⌘V do téhož adresáře); kurzor se postaví na
    /// první kopii, označení se zruší. Jen lokální disk.
    private func commandDuplicate() {
        guard let paths = localOperationItems(title: tr("Duplikovat"),
                                              message: tr("Duplikovat lze jen na lokálním disku."))?.paths else { return }
        let panel = activePanel
        importFiles(paths, into: panel, move: false) {
            panel.markAll(false)
        }
    }

    /// ⌘F1 / ⌃F1 – informace o jednotce (svazku), na které leží adresář
    /// aktivního panelu; u archivu jde o svazek se souborem archivu.
    private func commandDriveInfo() {
        guard let path = activePanel.nearestLocalPath else {
            showAlert(title: tr("Informace o jednotce"), text: tr("Informace o jednotce lze zobrazit jen pro lokální disk."))
            return
        }
        guard let info = VolumeInfo.load(path: path) else {
            showAlert(title: tr("Informace o jednotce"), text: tr("Informace o jednotce se nepodařilo zjistit:\n%@", path))
            return
        }
        presentSheet(DriveInfoDialog(info: info))
    }

    /// ⌘F2 / ⌃F2 – změna atributů označených položek (jinak položky pod kurzorem):
    /// jen pro čtení, skrytý, časy změny/vytvoření/otevření, i rekurzivně.
    private func commandChangeAttributes() {
        guard let window,
              case let (items, paths)? = localOperationItems(title: tr("Změnit atributy"),
                                                             message: tr("Atributy lze měnit jen na lokálním disku.")) else { return }
        AttributesDialog.run(on: window, items: items, firstPath: paths[0]) { [weak self] changes in
            guard let self, let changes else { return }
            self.runLocalChange(title: tr("Změnit atributy"),
                                progressTitle: tr("Změna atributů: %@", self.describeItems(items))) { state in
                try applyAttributeChanges(changes, to: paths, state: state)
            }
        }
    }

    /// F2 / Shift+F6 – přejmenování položky pod kurzorem.
    private func commandRename() {
        let panel = activePanel
        guard let item = panel.currentItem else { return }
        guard panel.location.vfs.writable else {
            showAlert(title: tr("Přejmenovat"), text: tr("Souborový systém je jen pro čtení."))
            return
        }
        // Jméno se upraví přímo v panelu (bez dialogu); nil = zrušeno / beze změny.
        let dir = panel.location.path
        let vfs = panel.location.vfs
        panel.view?.beginInlineRename { [weak self] newName in
            guard let newName else { return }
            do {
                try vfs.rename(dir: dir, oldName: item.name, newName: newName)
                panel.focus(name: newName)
                panel.reload()
            } catch let error as CoreError where error.isExistsConflict {
                // Jádro existující položku téhož jména nenahradí.
                self?.showAlert(title: tr("Přejmenovat"), text: tr("Položka „%@“ v tomto adresáři už existuje.", newName))
            } catch {
                self?.showAlert(title: tr("Přejmenovat"), text: error.localizedDescription)
            }
        }
    }

    /// F3 – interní prohlížeč (text/obrázek); z archivu/FTP přes dočasnou kopii.
    private func commandView() {
        let panel = activePanel
        guard let item = panel.currentItem, !item.isDir else { return }
        if let path = panel.localPath(of: item.name) {
            ViewerWindowController.open(path: path, title: path)
        } else {
            let title = panel.displayPath + "/" + item.name
            extractToTemp(item, vfs: panel.location.vfs, dir: panel.location.path) { localPath in
                ViewerWindowController.open(path: localPath, title: title)
            }
        }
    }

    /// F4 – otevření v textovém editoru (jen lokální soubory).
    private func commandEdit() {
        let panel = activePanel
        guard let item = panel.currentItem, !item.isDir else { return }
        guard let path = panel.localPath(of: item.name) else {
            showAlert(title: tr("Upravit"), text: tr("Upravovat lze jen soubory na lokálním disku."))
            return
        }
        openInEditor(path)
    }

    /// Otevře soubor ve výchozím textovém editoru systému.
    func openInEditor(_ path: String) {
        let url = URL(fileURLWithPath: path)
        if let editor = NSWorkspace.shared.urlForApplication(toOpen: .plainText) {
            NSWorkspace.shared.open([url], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    /// Shift+F4 – nový soubor a jeho otevření v editoru.
    private func commandNewFile() {
        let panel = activePanel
        guard let dir = panel.location.vfs.realPath(panel.location.path) else {
            showAlert(title: tr("Nový soubor"), text: tr("Nový soubor lze vytvořit jen na lokálním disku."))
            return
        }
        guard let name = promptText(title: tr("Nový soubor"), message: tr("Jméno nového souboru:"), value: tr("novy.txt"),
                                    okTitle: tr("Vytvořit"), selectBaseName: true) else { return }
        let path = (dir as NSString).appendingPathComponent(name)
        if !FileManager.default.fileExists(atPath: path) {
            guard FileManager.default.createFile(atPath: path, contents: Data()) else {
                showAlert(title: tr("Nový soubor"), text: tr("Soubor %@ nelze vytvořit.", path))
                return
            }
        }
        panel.focus(name: name)
        panel.reload()
        openInEditor(path)
    }

    /// F9 – aplikace Terminal v adresáři aktivního panelu (samostatné okno
    /// vedle vestavěného terminálu).
    private func commandTerminal() {
        guard let dir = activePanel.location.vfs.realPath(activePanel.location.path) else {
            showAlert(title: tr("Terminál"), text: tr("Terminál lze otevřít jen v adresáři na lokálním disku."))
            return
        }
        NSWorkspace.shared.open([URL(fileURLWithPath: dir)], withApplicationAt: Self.terminalApp,
                                configuration: NSWorkspace.OpenConfiguration())
    }

    /// Alt+F5 – zabalení položek do nového archivu ZIP nebo 7z (výchozí cíl:
    /// protější panel, výchozí formát ZIP). Vlastní dialog ve stylu Salamandera
    /// (cesta, Procházet…, formát, šifrování, přesun) místo NSSavePanelu: ten
    /// běží mimo proces aplikace, takže jeho tlačítka ani dotaz na přepsání
    /// nejdou ovládat Tabem a Enter z dalších polí se k němu nedostane.
    private func commandPack() {
        let panel = activePanel
        let items = panel.operationItems
        guard !items.isEmpty, let window else { return }
        // Balení ze zaheslovaného archivu potřebuje heslo ke čtení.
        let src = panel.location.vfs
        if !ensurePassword(src) { return }
        let baseName = items.count == 1 ? splitExtension(items[0].name).base : lastComponent(panel.location.path)
        let fileName = (baseName.isEmpty || baseName == "/" ? tr("archiv") : baseName) + "." + PackFormat.zip.fileExtension
        // Výchozí adresář: protější panel, jinak aktivní, jinak domovský
        // (archiv vzniká vždy na lokálním disku).
        let defaultDir = inactivePanel.location.vfs.realPath(inactivePanel.location.path)
            ?? src.realPath(panel.location.path) ?? NSHomeDirectory()
        // Přesun jen ze zapisovatelného zdroje; cesty položek pro kontrolu, že
        // archiv při přesunu neleží v přesouvaném adresáři.
        let canMove = src.writable
        let sourcePaths = canMove ? items.compactMap { panel.localPath(of: $0.name) }
            .map { URL(fileURLWithPath: $0).standardizedFileURL.path } : []
        let options = PackOptionsView(canMove: canMove, sourcePaths: sourcePaths)
        let dialog = PromptDialog(title: tr("Zabalit"), message: tr("Zabalit %@ do:", describeItems(items)),
                                  value: (defaultDir as NSString).appendingPathComponent(fileName),
                                  selectsBaseName: true, buttons: [tr("Zabalit")], accessory: options)
        // Formát a přípona cíle se drží spolu: přepnutí formátu v popupu změní
        // příponu archivu v cestě, napsaná přípona (.zip, .7z, .tar, .tar.gz,
        // .tgz) přepne formát.
        options.onFormatChange = { [weak dialog] format in
            guard let dialog else { return }
            dialog.text = Self.replacingArchiveExtension(of: dialog.text, with: format)
        }
        dialog.onTextChange = { text in
            if let format = PackFormat.from(path: text) {
                options.setFormat(format)
            }
        }
        // Procházet…: výběr adresáře (jméno archivu zůstane); NSOpenPanel jen
        // na adresáře se na přepsání neptá – to dělá až kontrola níže.
        options.onBrowse = { [weak dialog] in
            guard let dialog else { return }
            let current = Self.packDestination(dialog.text, defaultDir: defaultDir, format: options.format)
            let open = NSOpenPanel()
            open.canChooseFiles = false
            open.canChooseDirectories = true
            open.canCreateDirectories = true
            open.prompt = tr("Vybrat")
            open.directoryURL = current.deletingLastPathComponent()
            if open.runModal() == .OK, let dir = open.url {
                dialog.text = dir.appendingPathComponent(current.lastPathComponent).path
            }
        }
        // Kontroly před zavřením: volby, cílový adresář, přepsání existujícího
        // souboru (jádro by ho bez ptaní přepsalo). Při chybě dialog zůstane.
        dialog.shouldFinish = { [weak dialog] _ in
            guard let dialog else { return false }
            let url = Self.packDestination(dialog.text, defaultDir: defaultDir, format: options.format)
            let parent = url.deletingLastPathComponent().path
            let disk = Vfs.localDisk
            var message = options.validationMessage(for: url)
            if message == nil, !disk.isDir(parent) {
                message = tr("Adresář „%@“ neexistuje.", parent)
            }
            if message == nil, disk.isDir(url.path) {
                message = tr("„%@“ je adresář.", url.lastPathComponent)
            }
            if let message {
                PromptDialog.show(title: tr("Zabalit"), message: message, over: dialog.window)
                return false
            }
            if disk.exists(url.path) {
                return PromptDialog.show(title: tr("Zabalit"),
                                         message: tr("„%@“ už existuje. Chcete ho nahradit?", url.lastPathComponent),
                                         buttons: [tr("Nahradit")], showsCancel: true, over: dialog.window) == 0
            }
            return true
        }
        let response = dialog.run(over: window)
        focusActivePanel()
        guard response == 0 else { return }
        // Text pole se po zavření nemění – stejný cíl, jaký prošel kontrolou.
        let url = Self.packDestination(dialog.text, defaultDir: defaultDir, format: options.format)

        let dir = panel.location.path
        let names = items.map(\.name)
        let format = options.format
        let encryption = options.encryption
        let encryptNames = options.encryptNames
        let move = options.moveToArchive
        func pack() {
            // Archiv je hotový (chyba pak nastala až při mazání originálů
            // a archiv se nesmí smazat – originály už mohou chybět).
            var packed = false
            let title = move ? tr("Přesun %@ do archivu „%@“", describeItems(items), url.lastPathComponent)
                             : tr("Zabalování %@ do „%@“", describeItems(items), url.lastPathComponent)
            beginProgress(title: title, details: [tr("Z: %@", panel.displayPath), tr("Do: %@", url.path)]) { state in
                try Self.packArchive(src: src, srcDir: dir, names: names, dest: url.path, format: format,
                                     encryption: encryption, encryptNames: encryptNames, state: state)
                // Přesun: originály se mažou trvale a až po úspěšném zabalení.
                if move {
                    packed = true
                    try coreDelete(vfs: src, dir: dir, names: names, state: state)
                }
            } completion: { [weak self] result in
                guard let self else { return }
                self.endProgress()
                if case .failure(let error) = result, !packed, self.askPasswordAfterError(error, vfs: src) {
                    pack()
                    return
                }
                if case .failure(let error) = result {
                    // Nedokončený archiv po chybě/zrušení nenecháváme na disku;
                    // hotový archiv (chyba při mazání originálů) zůstává.
                    if !packed {
                        try? FileManager.default.removeItem(at: url)
                    }
                    self.showErrorUnlessCancelled(title: tr("Zabalování"), error)
                } else {
                    panel.markAll(false)
                }
                self.leftPanel.reload()
                self.rightPanel.reload()
            }
        }
        pack()
    }

    /// Cílový archiv podle textu z dialogu ⌥F5: ~ = domovský adresář, relativní
    /// cesta vůči výchozímu adresáři, bez přípony se doplní přípona formátu.
    /// - Parameters:
    ///   - typed: text z pole dialogu
    ///   - defaultDir: výchozí adresář (protější panel)
    ///   - format: zvolený formát archivu
    private static func packDestination(_ typed: String, defaultDir: String, format: PackFormat) -> URL {
        let path = resolveTypedPath(typed.trimmingCharacters(in: .whitespaces),
                                    in: Location(vfs: Vfs.localDisk, path: defaultDir))
        let url = URL(fileURLWithPath: path)
        return url.pathExtension.isEmpty ? URL(fileURLWithPath: path + "." + format.fileExtension) : url
    }

    /// Cesta s příponou podle formátu: přípona archivu (.zip, .7z, .tar,
    /// .tar.gz, .tgz – bez ohledu na velikost písmen) se nahradí, jiná přípona
    /// či cesta bez ní zůstane beze změny.
    /// - Parameters:
    ///   - path: text cesty z dialogu
    ///   - format: nový formát
    private static func replacingArchiveExtension(of path: String, with format: PackFormat) -> String {
        guard let current = PackFormat.suffix(of: path) else { return path }
        return String(path.dropLast(current.suffix.count)) + "." + format.fileExtension
    }

    /// Zabalí položky do archivu zvoleného formátu se zvoleným šifrováním.
    /// - Parameters:
    ///   - src, srcDir, names: zdrojové VFS, adresář a jména položek
    ///   - dest: cílová cesta archivu na lokálním disku
    ///   - format: ZIP, 7z, TAR nebo TAR.GZ
    ///   - encryption: šifrování z dialogu (u 7z jen AES-256 nebo žádné, u TAR žádné)
    ///   - encryptNames: u 7z šifrovat i jména souborů
    ///   - state: průběh a zrušení
    private static func packArchive(src: Vfs, srcDir: String, names: [String], dest: String, format: PackFormat,
                                    encryption: ZipEncryption, encryptNames: Bool, state: ProgressState) throws {
        switch format {
        case .zip:
            try corePackZip(src: src, srcDir: srcDir, names: names, dest: dest, encryption: encryption, state: state)
        case .sevenZip:
            let password = encryption.password
            try corePack7z(src: src, srcDir: srcDir, names: names, dest: dest, password: password.isEmpty ? nil : password,
                           encryptNames: encryptNames, state: state)
        case .tar, .tarGz:
            try corePackTar(src: src, srcDir: srcDir, names: names, dest: dest, gzip: format == .tarGz, state: state)
        }
    }

    /// Alt+F6 – rozbalení archivu pod kurzorem do protějšího panelu.
    private func commandUnpack() {
        let panel = activePanel
        let target = inactivePanel
        guard let item = panel.currentItem, !item.isDir else { return }
        // Archiv, který jádro nepřečte, dostane popis problému a nabídku rozbalit ho
        // nástrojem macOS; soubor, který archivem není, jen hlášku.
        let notSupported = tr("„%@“ není podporovaný archiv (ZIP, TAR, TAR.GZ, GZ, 7z, RAR) na lokálním disku.", item.name)
        guard let path = panel.localPath(of: item.name) else {
            showAlert(title: tr("Rozbalit"), text: notSupported)
            return
        }
        let archive: Vfs
        do {
            switch try openArchiveAskingPassword(path: path, name: item.name) {
            case .archive(let opened):
                archive = opened
            case .notArchive:
                showAlert(title: tr("Rozbalit"), text: notSupported)
                return
            case .cancelled:
                return
            }
        } catch {
            reportUnreadableArchive(path: path, name: item.name, problem: error.localizedDescription)
            return
        }
        guard target.location.vfs.writable else {
            showAlert(title: tr("Rozbalit"), text: tr("Cílový souborový systém je jen pro čtení."))
            return
        }
        guard let typed = promptText(title: tr("Rozbalit"), message: tr("Rozbalit „%@“ do:", item.name),
                                     value: target.location.path, okTitle: tr("Rozbalit")) else { return }
        let dst = target.location.vfs
        let dstDir = resolveTypedPath(typed, in: target.location)
        let names: [String]
        do {
            names = try archive.list("/").map(\.name)
            if !dst.isDir(dstDir) {
                try createDirectories(dst, dstDir)
            }
        } catch {
            showAlert(title: tr("Rozbalit"), text: error.localizedDescription)
            return
        }
        // Zaheslovaný archiv: heslo předem.
        guard ensurePassword(archive) else { return }
        func unpack(_ mode: OverwriteMode) {
            beginProgress(title: tr("Rozbaluji „%@“", item.name), details: [tr("Do: %@", target.displayPath(for: dstDir))]) { state in
                try coreCopy(src: archive, srcDir: "/", names: names, dst: dst, dstDir: dstDir, overwrite: mode, state: state)
            } completion: { [weak self] result in
                guard let self else { return }
                self.endProgress()
                if case .failure(let error) = result, (error as? CoreError)?.isExistsConflict == true, mode == .ask {
                    if let choice = self.askOverwrite() { unpack(choice) }
                    return
                }
                if case .failure(let error) = result, self.askPasswordAfterError(error, vfs: archive) {
                    unpack(mode)
                    return
                }
                if case .failure(let error) = result {
                    self.showErrorUnlessCancelled(title: tr("Rozbalit"), error)
                }
                target.reload()
            }
        }
        unpack(.ask)
    }

    /// Alt+F10 – velikost označených položek (adresáře rekurzivně přes hledání jádra).
    private func commandCalcSize() {
        let panel = activePanel
        let items = panel.operationItems
        guard !items.isEmpty else { return }
        let location = panel.location
        let totals = SizeTotals()
        beginProgress(title: tr("Počítám velikost: %@", describeItems(items)), details: [tr("V: %@", panel.displayPath)],
                      unit: .items) { state in
            for item in items {
                // Odkaz na adresář se neprochází – jeho cíl do velikosti nepatří.
                if item.isRealDir {
                    totals.add(dirs: 1)
                    let collector = FindCollector()
                    do {
                        try coreFind(vfs: location.vfs, root: joinPath(location.path, item.name), mask: "*",
                                     includeDirs: true, state: state, collector: collector)
                    } catch let error as CoreError where !error.isCancelledLike {
                        // Nečitelný označený adresář (např. odepřený přístup) se přeskočí
                        // a zůstane u něj „DIR“; nečitelné podadresáře přeskakuje už jádro.
                        continue
                    }
                    // Součty adresáře lokálně, do celkových jedním voláním (bez zámku na položku).
                    var dirFiles = 0, subdirs = 0
                    var dirBytes: UInt64 = 0
                    for found in collector.snapshot() {
                        if found.item.isDir {
                            subdirs += 1
                        } else {
                            dirFiles += 1
                            dirBytes += found.item.size
                        }
                    }
                    totals.add(files: dirFiles, dirs: subdirs, bytes: dirBytes)
                    // Hotový adresář hned ukáže v panelu velikost místo „DIR“
                    // (postupně, jak výpočet prochází označené adresáře).
                    let name = item.name
                    DispatchQueue.main.async {
                        panel.setDirSize(dirBytes, for: name, in: location)
                    }
                } else {
                    totals.add(files: 1, bytes: item.size)
                }
            }
        } completion: { [weak self] result in
            self?.endProgress()
            if case .failure(let error) = result {
                self?.showErrorUnlessCancelled(title: tr("Velikost"), error)
                return
            }
            let info = OccupiedSpaceInfo(panel: panel, items: items, totals: totals.snapshot())
            self?.presentSheet(OccupiedSpaceDialog(info: info))
        }
    }

    /// Ctrl+F10 – porovnání adresářů: označí soubory, které chybí nebo se liší v druhém panelu.
    private func commandCompare() {
        let left = leftPanel
        let right = rightPanel
        let leftFiles = Dictionary(left.items.filter { !$0.isDir }.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        let rightFiles = Dictionary(right.items.filter { !$0.isDir }.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        // Liší se: chybí na druhé straně, jiná velikost, nebo je novější.
        func differs(_ item: Item, _ other: Item?) -> Bool {
            guard let other else { return true }
            return item.size != other.size || item.mtime > other.mtime
        }
        let leftMarks = Set(leftFiles.values.filter { differs($0, rightFiles[$0.name]) }.map(\.name))
        let rightMarks = Set(rightFiles.values.filter { differs($0, leftFiles[$0.name]) }.map(\.name))
        left.setMarked(leftMarks)
        right.setMarked(rightMarks)
        if leftMarks.isEmpty && rightMarks.isEmpty {
            showAlert(title: tr("Porovnat adresáře"), text: tr("Adresáře obsahují stejné soubory."), icon: NSApp.applicationIconImage)
        }
    }

    /// ⌃⇧. – převzít adresář z druhého panelu (aktivní panel přejde tam, kde je druhý).
    private func commandSameDir() {
        activePanel.adoptLocation(of: inactivePanel)
    }

    /// ⌃. / ⌘. – poslat aktuální adresář do druhého panelu (druhý panel přejde sem)
    /// (aktivní panel i jeho kurzor zůstávají).
    private func commandSameDirOther() {
        inactivePanel.adoptLocation(of: activePanel)
    }

    /// Num +/- – označení/odznačení podle masky.
    private func commandMarkByMask(select: Bool) {
        let actionTitle = select ? tr("Označit") : tr("Odznačit")
        guard let mask = promptText(title: actionTitle,
                                    message: tr("Maska souborů (např. *.txt;*.md, vyloučení za |: *.*|*.bak):"), value: "*.*",
                                    okTitle: actionTitle) else { return }
        do {
            try activePanel.markByMask(mask, select: select, includeDirs: false)
        } catch {
            // Chybná maska (např. dva oddělovače „|“).
            showAlert(title: actionTitle, text: error.localizedDescription)
        }
    }

    /// ⌘U – prohodí panely (levý ↔ pravý) včetně jejich obsahu.
    private func swapPanels() {
        swap(&leftPanel, &rightPanel)
        swap(&leftView, &rightView)
        panelStack.setViews([leftView, middleBar, rightView], in: .leading)
        pinEqualPanelWidths()
        saveViewModes()
        activate(activePanel)
    }

    /// Aplikace Terminal macOS (F9).
    private static let terminalApp = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")

    // MARK: - Vestavěný terminál

    /// ⌘F12 – roztáhne terminál na celé okno (panely a lišta disků se skryjí),
    /// nebo ho vrátí na jeden řádek pod panely; po návratu má fokus vždy
    /// aktivní panel (i když byl předtím fokus v řádku terminálu).
    private func setTerminalExpanded(_ expanded: Bool) {
        guard expanded != terminalPane.isExpanded else { return }
        // Úprava cesty či jména v panelu se ukončí dřív, než panely zmizí.
        if expanded { window?.makeFirstResponder(nil) }
        NSLayoutConstraint.deactivate(expanded ? lineLayout : fullLayout)
        NSLayoutConstraint.activate(expanded ? fullLayout : lineLayout)
        panelArea.isHidden = expanded
        terminalPane.setExpanded(expanded)
        // Ikona na liště ukazuje, kam tlačítko přepne (roztáhnout / zpět na řádek).
        topBar.setSymbol(Self.terminalFullSymbol(expanded: expanded), for: .terminalFull)
        // Roztažený terminál dostane fokus sám (focusActivePanel to ví).
        focusActivePanel()
    }

    /// Ikona tlačítka ⌘F12 na nástrojové liště podle stavu terminálu.
    /// - Parameter expanded: terminál je roztažený na celé okno
    /// - Returns: jméno SF Symbolu – šipky ven (roztáhnout), nebo dovnitř (zpět na řádek)
    private static func terminalFullSymbol(expanded: Bool) -> String {
        expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
    }

    /// Požádá terminál o přechod do lokálního adresáře aktivního panelu
    /// (opakovanou žádost o stejný adresář terminál ignoruje; v archivu a na
    /// serveru zůstává shell, kde byl).
    private func syncTerminalDirectory() {
        if let directory = activePanel.localDirectory {
            terminalPane.requestDirectory(directory)
        }
    }

    /// „cd“ v terminálu: aktivní panel přejde do adresáře shellu.
    private func followTerminal(to directory: String) {
        let panel = activePanel
        if let current = panel.localDirectory, terminalPane.isShellDirectory(current) { return }
        openDrive(directory, in: panel)
    }

    /// ⌃↩ – celá cesta položky pod kurzorem na řádek terminálu a fokus do
    /// terminálu (soubor se tak dá rovnou spustit i jako argument použít
    /// odkudkoli). V archivu a na FTP/SFTP, kde lokální cesta není, se vloží
    /// jen jméno.
    private func insertCurrentItemIntoTerminal() {
        guard let item = activePanel.currentItem else { return }
        insertIntoTerminal(activePanel.localPath(of: item.name) ?? item.name)
    }

    /// Vloží argument (cestu či jméno) ošetřený pro shell (shellQuote) a s mezerou za
    /// ním na řádek terminálu a předá terminálu fokus.
    /// - Parameter argument: text vkládaný jako jeden argument příkazu
    private func insertIntoTerminal(_ argument: String) {
        terminalPane.insert(shellQuote(argument) + " ")
        terminalPane.focus()
    }

    /// Spustí příkaz ve vestavěném terminálu v daném adresáři a terminál
    /// roztáhne na celé okno, aby byl vidět výstup.
    /// - Parameters:
    ///   - command: text příkazu
    ///   - dir: pracovní adresář
    private func runInTerminal(_ command: String, in dir: String) {
        guard terminalPane.run(command, in: dir) else {
            showAlert(title: tr("Terminál"),
                      text: tr("V terminálu běží jiný program nebo je na jeho řádku rozepsaný příkaz. Dokončete ho a zkuste to znovu."))
            return
        }
        setTerminalExpanded(true)
    }

    /// F1 – přehled ovládání.
    private func showHelp() {
        // Celý text je jeden klíč překladu (řádky spojené +).
        let text = tr("Panely: ↑↓ PgUp PgDn Home End – pohyb, Enter – otevřít (adresář, archiv, soubor; shell skript spustit v terminálu),\n"
            + "⌘Enter – spustit systémově (aplikace .app, soubor ve výchozí aplikaci),\n"
            + "⌫ – nadřazený adresář, Tab – druhý panel, ⌃Tab – řádek terminálu pod panely a zpět\n"
            + "(shell v adresáři aktivního panelu), ⌘F12 – terminál na celé okno a zpět,\n"
            + "⌘T – nová záložka terminálu (⇧⌘W zavřít, ⌥⌘← / ⌥⌘→ přepnout, v terminálu ⌘1–⌘9 podle pořadí),\n"
            + "⌃Enter – jméno položky do terminálu, ⌘N – nové okno,\n"
            + "Space / Insert / ⇧↑↓ / ⌘klik – označit, Num + / − / * – maska / invertovat,\n"
            + "⌘A – označit vše (znovu = zrušit), ⌃D – nic, ⌘D – duplikovat, psaní písmen – rychlé hledání,\n"
            + "⌥← / ⌥→ – historie, ⌘\\ – kořen, ⌃H – skryté soubory.\n"
            + "⌘C / ⌘X / ⌘V – kopírovat / vyjmout / vložit soubory přes schránku (i z Finderu a do něj);\n"
            + "soubory lze myší přetahovat mezi panely, z jiné aplikace i do ní – jako ve Finderu:\n"
            + "na stejném disku přesun (s ⌥ kopie), na jiný disk kopie (s ⌘ přesun).\n"
            + "⌘. (⌃.) – poslat aktuální adresář do druhého panelu (přepne se druhý panel).\n"
            + "⌘⇧. (⌃⇧.) – převzít adresář z druhého panelu (přepne se aktivní panel).\n"
            + "\n"
            + "F2 přejmenovat, F3 zobrazit, F4 upravit, F5 kopírovat, F6 přesunout,\n"
            + "F7 nový adresář, F8 do koše (⇧F8 / ⌘F8 trvale), F9 Terminal.app, F10 ukončit, F11 FTP/SFTP, ⇧F11 síť Windows, F12 odpojit.\n"
            + "⇧F3 zobrazit ve Finderu, ⇧F4 nový soubor, ⇧F7 změnit adresář, ⌘F2 / ⌃F2 atributy, ⌥↩ / ⌘I vlastnosti, ⌃P oprávnění, ⌃F3–F6 řazení, ⌃F9 obnovit, ⌃F10 porovnat,\n"
            + "⌥F1/⌥F2 disk vlevo/vpravo (v nabídce ⌥↑/⌥↓ mění pořadí disků), ⌘F1 / ⌃F1 informace o jednotce,\n"
            + "⌥F5 zabalit, ⌥F6 rozbalit, ⌥F7 hledat, ⌥F10 velikost.\n"
            + "\n"
            + "Uvedené zkratky jsou výchozí – kromě šipek, PgUp/PgDn, Home/End, Enter, Tab,\n"
            + "Esc, ⌫ a mezerníku je lze změnit v Nastavení › Klávesnice.\n"
            + "\n"
            + "Tip: na klávesnici Macu F-klávesy vyžadují Fn, nebo zapněte\n"
            + "„Používat F1, F2 atd. jako standardní funkční klávesy“ v nastavení klávesnice.")
        showAlert(title: tr("MicroCommander – ovládání"), text: text, icon: NSApp.applicationIconImage)
    }

    /// Uloží obsah okna jako PNG (vývojářský snímek, viz SAL_SNAPSHOT).
    func saveSnapshot(to path: String) {
        guard let view = window?.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    // MARK: - Menu

    /// Příkazy dostupné z hlavního menu (tag položky = index).
    static let menuCommands = Command.allCases

    static func menuCommandIndex(_ command: Command) -> Int {
        menuCommands.firstIndex(of: command) ?? 0
    }

    @objc func menuCommand(_ sender: NSMenuItem) {
        guard sender.tag >= 0, sender.tag < MainWindowController.menuCommands.count else { return }
        perform(MainWindowController.menuCommands[sender.tag])
    }

    /// Položky menu jsou neaktivní, dokud je otevřený sheet (progress, dialog);
    /// zaškrtnutí ukazuje aktuální režim zobrazení a skryté soubory.
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        // Zkratku potřebnou pro psaní (⌃písmeno, ⌘C…) nechá menu textovému poli –
        // stejné pravidlo jako monitor kláves (KeyBindings.isTextEditingKey).
        let keyEvent = NSApp.currentEvent.flatMap { $0.type == .keyDown && $0.window === window ? $0 : nil }
        if let keyEvent, !isPanelResponder(window?.firstResponder), KeyBindings.isTextEditingKey(keyEvent) {
            return false
        }
        if menuItem.action == #selector(menuCommand(_:)),
           menuItem.tag >= 0, menuItem.tag < MainWindowController.menuCommands.count {
            let command = MainWindowController.menuCommands[menuItem.tag]
            // Klávesy, které si nechává terminál, menu nezachytí (viz allowsShortcut).
            if let keyEvent, !allowsShortcut(command, key: keyEvent) { return false }
            // Zavření a přepínání záložek terminálu jen s více záložkami.
            if command.needsTerminalTabs, terminalPane.tabCount < 2 { return false }
            // Schránka: kopírovat a vyjmout jen položky z lokálního disku, vložit
            // jen soubory a jen tam, kam lze zapisovat.
            switch command {
            case .clipboardCopy, .clipboardCut:
                if clipboardSourcePaths.isEmpty { return false }
            case .clipboardPaste:
                if !activePanel.location.vfs.writable || !FileClipboard.hasFiles() { return false }
            // Zobrazit ve Finderu jen s cestou na disku (ne na FTP/SFTP); stejná
            // podmínka jako finderTarget(of:) == nil, ale bez průchodu řádky.
            case .revealInFinder:
                if activePanel.nearestLocalPath == nil { return false }
            default:
                break
            }
            if command == .toggleHidden {
                menuItem.state = showHiddenFiles ? .on : .off
            } else if let mode = command.viewMode {
                menuItem.state = mode == view(of: activePanel).viewMode ? .on : .off
            }
            return window?.attachedSheet == nil
        }
        return true
    }

    /// Menu režimů zobrazení u kurzoru myši (tlačítko na liště).
    private func showViewModeMenu() {
        guard let contentView = window?.contentView, let window else { return }
        let point = contentView.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        viewModeMenu().popUp(positioning: nil, at: point, in: contentView)
    }

    // MARK: - Dialogy operací

    /// Popis položek operace pro nadpisy: „jméno“ u jedné, jinak „N položek“.
    /// - Parameter items: položky operace
    private func describeItems(_ items: [Item]) -> String {
        describeItems(count: items.count, name: items.first?.name ?? "")
    }

    /// Popis operovaných položek v titulku („Kopírování „x““ / „Kopírování 5 položek“);
    /// „položek“ je 2. pád, který česky platí pro každý počet větší než 1.
    /// - Parameters:
    ///   - count: počet položek
    ///   - name: jméno položky (použije se jen pro jednu položku)
    private func describeItems(count: Int, name: String) -> String {
        count == 1 ? tr("„%@“", name) : tr("%@ položek", String(count))
    }

    /// Otevře progress dialog a spustí operaci na pozadí.
    /// - Parameters:
    ///   - title: nadpis dialogu (co se děje a s čím)
    ///   - details: řádky s podrobnostmi pod nadpisem (Z: …, Do: …, V: …)
    ///   - unit: v čem operace hlásí průběh (bajty přenosu / zpracované položky)
    ///   - dismissOnCancel: Zrušit dialog hned zavře a výsledek operace
    ///     (doběhne na pozadí) se zahodí – pro operace, které zrušit nejdou (připojení)
    ///   - operation: operace na pozadí (dostane stav pro průběh a zrušení)
    ///   - completion: výsledek operace na hlavním vlákně
    func beginProgress(title: String, details: [String] = [], unit: ProgressUnit = .bytes, dismissOnCancel: Bool = false,
                       operation: @escaping (ProgressState) throws -> Void,
                       completion: @escaping (Result<Void, Error>) -> Void) {
        let dialog = ProgressDialog(title: title, details: details, unit: unit, parentWindow: window)
        progressDialog = dialog
        dialog.begin()
        let state = dialog.state
        if dismissOnCancel {
            dialog.onCancel = { [weak self] in self?.endProgress() }
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try operation(state) }
            DispatchQueue.main.async {
                if dismissOnCancel && state.isCancelled { return }
                completion(result)
            }
        }
    }

    /// Zavře progress dialog a vrátí fokus do panelu.
    func endProgress() {
        progressDialog?.close()
        progressDialog = nil
        focusActivePanel()
    }

    /// Chybové hlášení; zrušení uživatelem se nehlásí.
    private func showErrorUnlessCancelled(title: String, _ error: Error) {
        if let error = error as? CoreError, error.isCancelledLike { return }
        showAlert(title: title, text: error.localizedDescription)
    }

    /// Zobrazí kontroler jako sheet nad hlavním oknem. Kontroler se drží
    /// v `sheetController` po celou dobu sheetu (jinak tlačítka nereagují),
    /// po zavření se vrátí fokus do panelu.
    func presentSheet(_ controller: NSWindowController) {
        sheetController = controller
        window!.beginSheet(controller.window!) { [weak self] _ in
            self?.sheetController = nil
            self?.focusActivePanel()
        }
    }

    /// Hlášení ve stylu Salamandera s tlačítkem OK (Enter i Escape ho zavřou).
    /// - Parameter icon: ikona vlevo – výstraha u chyb a upozornění, ikona
    ///   aplikace (NSApp.applicationIconImage) u informací
    func showAlert(title: String, text: String, icon: NSImage? = PromptDialog.cautionIcon) {
        PromptDialog.show(title: title, message: text, icon: icon, over: window)
        focusActivePanel()
    }

    /// Dotaz s výstražnou ikonou ve stylu Salamandera (Enter = první tlačítko,
    /// Escape = zrušit); titulek jen opakuje text, proto bez nadpisu.
    /// - Returns: index stisknutého tlačítka, nil při zrušení
    private func ask(title: String, text: String, buttons: [String]) -> Int? {
        let response = PromptDialog.show(title: title, showsHeading: false, message: text, buttons: buttons,
                                         showsCancel: true, over: window)
        focusActivePanel()
        return response
    }

    /// Potvrzovací dotaz (Enter = potvrdit, Escape = zrušit).
    private func confirm(title: String, text: String, okTitle: String) -> Bool {
        ask(title: title, text: text, buttons: [okTitle]) == 0
    }

    /// Textový vstupní dialog ve stylu Salamandera; nil = zrušeno.
    /// selectBaseName označí jméno bez přípony.
    func promptText(title: String, message: String, value: String, okTitle: String = "OK",
                    selectBaseName: Bool = false) -> String? {
        let dialog = PromptDialog(title: title, message: message, value: value,
                                  selectsBaseName: selectBaseName, buttons: [okTitle])
        let response = dialog.run(over: window)
        focusActivePanel()
        guard response == 0 else { return nil }
        let result = dialog.text.trimmingCharacters(in: .whitespaces)
        return result.isEmpty ? nil : result
    }
}

/// Dočasné soubory aplikace: kopie položek rozbalených z archivů a serverů
/// (F3, Enter, ⌘Enter). Kopie vzniklé za běhu se
/// smažou při ukončení aplikace; co zbylo po pádu, uklidí další spuštění.
enum TempFiles {
    /// Společný začátek jmen (podle něj se pozná, co uklízet).
    private static let prefix = "microcommander-"
    /// Zbytky starší než tento čas se při spuštění smažou (mladší mohou
    /// patřit jiné běžící instanci).
    private static let staleAfter: TimeInterval = 24 * 3600
    /// Adresáře vytvořené za tohoto běhu (jen z hlavního vlákna).
    private static var created: [String] = []

    /// Nová jedinečná cesta v dočasném adresáři systému (nic nevytváří).
    static func newPath(suffix: String = "") -> String {
        (NSTemporaryDirectory() as NSString).appendingPathComponent(prefix + UUID().uuidString + suffix)
    }

    /// Vytvoří nový dočasný adresář (při ukončení aplikace se smaže).
    static func makeDirectory() throws -> String {
        let path = newPath()
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        created.append(path)
        return path
    }

    /// Smaže adresáře vytvořené za tohoto běhu (ukončení aplikace).
    static func removeCreated() {
        created.forEach { try? FileManager.default.removeItem(atPath: $0) }
        created.removeAll()
    }

    /// Smaže staré zbytky po dřívějších bězích (pád, vynucené ukončení).
    static func removeStale() {
        let directory = NSTemporaryDirectory()
        let fileManager = FileManager.default
        guard let names = try? fileManager.contentsOfDirectory(atPath: directory) else { return }
        for name in names where name.hasPrefix(prefix) {
            let path = (directory as NSString).appendingPathComponent(name)
            let modified = (try? fileManager.attributesOfItem(atPath: path))?[.modificationDate] as? Date
            if let modified, Date().timeIntervalSince(modified) > staleAfter {
                try? fileManager.removeItem(atPath: path)
            }
        }
    }
}

/// Součty pro výpočet velikosti (plněné z pracovního vlákna).
final class SizeTotals {
    private let lock = NSLock()
    private var files = 0
    private var dirs = 0
    private var bytes: UInt64 = 0

    func add(files: Int = 0, dirs: Int = 0, bytes: UInt64 = 0) {
        lock.lock()
        self.files += files
        self.dirs += dirs
        self.bytes += bytes
        lock.unlock()
    }

    func snapshot() -> (files: Int, dirs: Int, bytes: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        return (files, dirs, bytes)
    }
}

/// Uzavře jméno do uvozovek pro shell, pokud obsahuje mezery či zvláštní znaky.
func shellQuote(_ text: String) -> String {
    let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-/+@%:,"))
    if text.unicodeScalars.allSatisfy({ safe.contains($0) }) {
        return text
    }
    return "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

/// Kódy kláves macOS (virtual key codes).
enum KeyCode {
    static let returnKey: UInt16 = 36
    static let enter: UInt16 = 76
    static let tab: UInt16 = 48
    static let space: UInt16 = 49
    static let backspace: UInt16 = 51
    static let escape: UInt16 = 53
    static let forwardDelete: UInt16 = 117
    static let insert: UInt16 = 114
    static let home: UInt16 = 115
    static let end: UInt16 = 119
    static let pageUp: UInt16 = 116
    static let pageDown: UInt16 = 121
    static let left: UInt16 = 123
    static let right: UInt16 = 124
    static let down: UInt16 = 125
    static let up: UInt16 = 126
    static let keypadPlus: UInt16 = 69
    static let keypadMinus: UInt16 = 78
    static let keypadMultiply: UInt16 = 67
    /// Klávesa tečky (stejná fyzická klávesa ve všech rozloženích).
    static let period: UInt16 = 47
    /// Číslice 1–9 na hlavní klávesnici (pro ⌥1–⌥6 režimy zobrazení).
    static let digits: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
    /// Číslice 0 na hlavní klávesnici.
    static let digitZero: UInt16 = 29

    /// Číslice 0–9 podle stisknuté klávesy: horní řada podle kódu klávesy (česká
    /// klávesnice dává bez Shiftu +ěšč…), jinak podle znaku (numerická klávesnice,
    /// jiná rozložení); nil = jiná klávesa.
    static func digitValue(_ event: NSEvent) -> Int? {
        if event.keyCode == digitZero { return 0 }
        if let index = digits.firstIndex(of: event.keyCode) { return index + 1 }
        if let value = event.charactersIgnoringModifiers?.first?.wholeNumberValue, (0...9).contains(value) {
            return value
        }
        return nil
    }

    /// Číslice 0–9 stisknutá jen s ⌘; nil = jiná klávesa nebo jiné modifikátory.
    static func commandDigit(_ event: NSEvent) -> Int? {
        guard event.modifierFlags.intersection([.shift, .control, .option, .command]) == .command else { return nil }
        return digitValue(event)
    }
    /// F1–F12 v pořadí.
    static let functionKeys: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]

    /// Znak F-klávesy (NSF1FunctionKey + n − 1) – keyEquivalent menu i syntetické události.
    static func functionKeyString(_ number: Int) -> String {
        String(UnicodeScalar(NSF1FunctionKey + number - 1)!)
    }
}

/// Diagnostický záznam stisknutých kláves do ~/Library/Logs/MicroCommander/keys.log.
/// Slouží k odhalení, co posílá konkrétní klávesnice (kód klávesy, znak, modifikátory).
enum KeyLog {
    /// Zapnuto volbou `keyLog` v uživatelských předvolbách aplikace.
    static var enabled: Bool { UserDefaults.standard.bool(forKey: "keyLog") }

    /// Cesta k souboru se záznamem.
    static var path: String {
        (NSHomeDirectory() as NSString).appendingPathComponent("Library/Logs/MicroCommander/keys.log")
    }

    /// Formát času záznamu (vytváření formatteru je drahé – jednou).
    private static let timestamp = ISO8601DateFormatter()

    /// Připíše libovolnou poznámku (např. spuštěný příkaz).
    static func note(_ text: String) {
        append(timestamp.string(from: Date()) + " " + text + "\n")
    }

    /// Připíše jeden řádek: čas, kód klávesy, znaky (hex), modifikátory, kdo má fokus.
    static func write(_ event: NSEvent, responder: NSResponder?) {
        let scalars = (event.charactersIgnoringModifiers ?? "").unicodeScalars.map { String(format: "U+%04X", $0.value) }
        let responderName = responder.map { String(describing: type(of: $0)) } ?? "-"
        let line = String(format: "%@ keyCode=%d chars=%@ flags=0x%lx responder=%@\n",
                          timestamp.string(from: Date()), Int(event.keyCode),
                          scalars.joined(separator: ","), event.modifierFlags.rawValue, responderName)
        append(line)
    }

    /// Připsání textu na konec souboru se záznamem.
    private static func append(_ line: String) {
        let directory = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        // Připsání na konec souboru (vytvoří ho, pokud neexistuje).
        if let handle = FileHandle(forWritingAtPath: path) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            FileManager.default.createFile(atPath: path, contents: Data(line.utf8))
        }
    }
}

/// Interprety, jejichž skripty Enter v panelu spouští v Terminalu.
private let shellInterpreters: Set<String> = ["sh", "bash", "zsh", "dash", "ksh"]

/// Interpret spustitelného skriptu podle shebangu (`#!/bin/bash` → „bash“,
/// `#!/usr/bin/env python3` → „python3“); nil = soubor není spustitelný nebo
/// nezačíná `#!`. Přípona nerozhoduje.
/// - Parameter path: lokální cesta souboru
func scriptInterpreter(atPath path: String) -> String? {
    guard FileManager.default.isExecutableFile(atPath: path),
          let handle = FileHandle(forReadingAtPath: path) else { return nil }
    defer { try? handle.close() }
    // Stačí první řádek (shebang) – čte se nejvýš 256 bajtů.
    guard let head = try? handle.read(upToCount: 256), head.starts(with: Array("#!".utf8)),
          let line = String(data: head.dropFirst(2).prefix { $0 != 0x0A }, encoding: .utf8) else { return nil }
    // Interpret = první slovo; u „env“ první slovo, které není přepínač (env -S …).
    let words = line.split(whereSeparator: \.isWhitespace).map(String.init)
    guard let first = words.first else { return nil }
    let name = lastComponent(first) == "env"
        ? words.dropFirst().first { !$0.hasPrefix("-") && !$0.contains("=") }
        : first
    return name.map(lastComponent)
}

/// Je soubor spustitelný shell skript (shebang sh/bash/zsh/dash/ksh)?
/// - Parameter path: lokální cesta souboru
func isShellScript(atPath path: String) -> Bool {
    scriptInterpreter(atPath: path).map(shellInterpreters.contains) ?? false
}

/// Zapíše text do systémové schránky (nahradí její obsah).
func copyTextToPasteboard(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

/// Soubory v systémové schránce a v tažení myší (jako odkazy na soubory na
/// disku – stejně s nimi pracuje Finder, takže kopírování a vkládání funguje
/// i mezi aplikacemi).
enum FileClipboard {
    /// Čtení jen odkazů na soubory (webové adresy se ignorují).
    private static let fileURLOptions: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]

    /// Stav schránky (changeCount) po posledním Vyjmout; dokud se schránka
    /// nezmění, vložení v panelu soubory přesune.
    private static var cutChangeCount: Int?

    /// Zapíše soubory do schránky (nahradí její obsah).
    /// - Parameters:
    ///   - paths: cesty souborů a adresářů na lokálním disku
    ///   - cut: vyjmout – vložení v panelu je přesune (Finder přesouvá přes ⌥⌘V)
    static func write(paths: [String], cut: Bool) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects(paths.map { URL(fileURLWithPath: $0) as NSURL })
        cutChangeCount = cut ? pasteboard.changeCount : nil
    }

    /// Jsou soubory ve schránce vyjmuté (⌘X) a mají se vložením přesunout?
    static var isCut: Bool { cutChangeCount == NSPasteboard.general.changeCount }

    /// Obsahuje schránka (nebo tažení) soubory?
    static func hasFiles(in pasteboard: NSPasteboard = .general) -> Bool {
        pasteboard.canReadObject(forClasses: [NSURL.self], options: fileURLOptions)
    }

    /// Cesty souborů ve schránce (nebo v tažení); prázdné, když v ní soubory nejsou.
    static func paths(from pasteboard: NSPasteboard = .general) -> [String] {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: fileURLOptions) as? [NSURL] ?? []
        // Finder může dát odkaz na soubor podle ID (file:///.file/id=…) – převod na cestu.
        return urls.compactMap { $0.filePathURL?.path }
    }
}

/// Zkopíruje soubor nebo adresář do téhož adresáře pod volným jménem
/// („jméno kopie.txt“, „jméno kopie 2.txt“ … jako Duplikovat ve Finderu).
/// - Parameter path: cesta položky na lokálním disku
/// - Returns: jméno vytvořené kopie
@discardableResult
func duplicateLocalItem(atPath path: String) throws -> String {
    let manager = FileManager.default
    var isDirectory: ObjCBool = false
    _ = manager.fileExists(atPath: path, isDirectory: &isDirectory)
    // Přípona zůstává na konci jména; adresář se bere celým jménem.
    let name = lastComponent(path)
    let parts = isDirectory.boolValue ? (base: name, ext: "") : splitExtension(name)
    var index = 1
    while true {
        let suffix = index == 1 ? tr(" kopie") : tr(" kopie %@", String(index))
        let copyName = parts.base + suffix + (parts.ext.isEmpty ? "" : "." + parts.ext)
        let target = joinPath(parentPath(path), copyName)
        if !manager.fileExists(atPath: target) {
            try manager.copyItem(atPath: path, toPath: target)
            return copyName
        }
        index += 1
    }
}


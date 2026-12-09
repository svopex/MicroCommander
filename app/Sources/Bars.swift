// SPDX-FileCopyrightText: 2026 Open Samandarin Authors
// SPDX-License-Identifier: GPL-2.0-or-later

// Lišty hlavního okna podle Salamandera: horní nástrojová lišta, lišta disků,
// prostřední lišta mezi panely a spodní lišta F-kláves (popisky se mění podle
// držených modifikátorů Shift/Ctrl/Alt). Vestavěný terminál je v TerminalPane.swift.

import AppKit

/// Písmo a ikony ostatních prvků hlavního okna (nástrojová lišta, lišta mezi
/// panely, řádek adresáře, informační řádek, lišta a nabídka disků, lišta
/// F-kláves, terminál) podle Nastavení › Hlavní okno › Písmo okna; seznam
/// souborů má vlastní Písmo panelu. Zvolené písmo platí pro všechny texty kromě
/// terminálu (ten zůstává neproporcionální). Prvky si drží vzájemné rozdíly
/// původních velikostí (11, 12, 13 pt) – k nim se přičte rozdíl zvolené velikosti
/// od výchozích 11 pt; výšky lišt a řádků rostou s výškou řádku písma, ikony
/// a tlačítka poměrem velikostí (`scale`).
enum WindowFont {
    /// Zvolené písmo okna (čte se z nastavení jen při reload).
    private(set) static var choice = Settings.windowFont

    /// Znovu načte písmo z nastavení (po změně Písma okna).
    static func reload() {
        choice = Settings.windowFont
    }

    /// Rozdíl zvolené velikosti od výchozí.
    private static var delta: CGFloat {
        CGFloat(choice.size - FontChoice.windowDefault.size)
    }

    /// Poměr zvolené velikosti k výchozí – měřítko ikon a tlačítek lišt.
    static var scale: CGFloat {
        CGFloat(choice.size / FontChoice.windowDefault.size)
    }

    /// Rozměr prvku (původně `base` bodů) zvětšený měřítkem, zaokrouhlený na celé body.
    static func scaled(_ base: CGFloat) -> CGFloat {
        (base * scale).rounded()
    }

    /// Kopie ikony 16 px zvětšená měřítkem `scale` (původní obrázek se nemění).
    /// - Parameter image: ikona (obrázek souboru i symbol SF)
    static func icon(_ image: NSImage?) -> NSImage? {
        guard let copy = image?.copy() as? NSImage else { return nil }
        // Symbol si zachová poměr stran, zvětší se delší strana.
        let side = scaled(16)
        let size = copy.size
        let ratio = max(size.width, size.height) > 0 ? side / max(size.width, size.height) : 1
        copy.size = NSSize(width: size.width * ratio, height: size.height * ratio)
        return copy
    }

    /// Konfigurace symbolů SF tlačítek lišt: při výchozí velikosti nil (beze
    /// změny vzhledu), jinak symbol zvětšený měřítkem.
    static var symbolConfiguration: NSImage.SymbolConfiguration? {
        scale == 1 ? nil : NSImage.SymbolConfiguration(pointSize: 13 * scale, weight: .regular)
    }

    /// Velikost prvku, který měl původně `baseSize` bodů.
    static func size(_ baseSize: CGFloat) -> CGFloat {
        baseSize + delta
    }

    /// Zvolené písmo prvku s původní velikostí `baseSize`.
    static func regular(_ baseSize: CGFloat) -> NSFont {
        choice.font(ofSize: size(baseSize))
    }

    /// Tučná varianta zvoleného písma (písmo bez tučného řezu zůstane běžné).
    static func bold(_ baseSize: CGFloat) -> NSFont {
        regular(baseSize).boldVariant
    }

    /// Sdílená sazba pro výpočet výšky řádku písma (height).
    private static let layout = NSLayoutManager()

    /// Výška lišty či řádku: původní výška + o kolik se změnila výška řádku
    /// písma oproti výchozí velikosti (menší písmo ji o tolik sníží).
    /// - Parameters:
    ///   - baseHeight: výška při výchozí velikosti
    ///   - baseSize: původní velikost písma prvku
    static func height(_ baseHeight: CGFloat, baseSize: CGFloat) -> CGFloat {
        let difference = layout.defaultLineHeight(for: regular(baseSize))
            - layout.defaultLineHeight(for: NSFont.systemFont(ofSize: baseSize))
        return baseHeight + ceil(difference)
    }
}

extension NSFont {
    /// Tučná varianta písma (písmo bez tučného řezu zůstane běžné).
    var boldVariant: NSFont {
        NSFontManager.shared.convert(self, toHaveTrait: .boldFontMask)
    }
}

/// Příkazy aplikace – sdílené menu, lištami i klávesami.
/// CaseIterable: tag položky menu = index v `Command.allCases`.
enum Command: CaseIterable {
    case help, rename, view, edit, newFile, copy, move, duplicate, mkdir, changeDir, delete, deletePermanent
    case terminal, terminalFull, terminalNewTab, terminalCloseTab, terminalNextTab, terminalPreviousTab
    case newWindow, quit, connect, network, disconnect
    case sortName, sortExt, sortTime, sortSize, refresh, compare
    case driveLeft, driveRight, driveInfo, editPlaces, pack, unpack, find, calcSize
    case back, forward, up, root, home, swap, sameDir, sameDirOther, toggleHidden, copyDirPath, revealInFinder, changeAttributes
    case properties, permissions
    case clipboardCopy, clipboardCut, clipboardPaste
    case selectMask, unselectMask, invertMarks, selectAll, unselectAll
    case viewMenu, viewBrief, viewDetailed, viewIcons, viewThumbnails, viewTiles, viewTypes
    // Pohyb a označování v panelu (dřív pevné klávesy, teď v Nastavení › Klávesnice).
    case openItem, launchItem, firstItem, lastItem, toggleMark, insertLeftPath, insertRightPath
    // Terminál: fokus panel ↔ terminál, jméno položky na řádek, záložky podle čísla.
    case toggleTerminalFocus, insertNameToTerminal
    case terminalTab1, terminalTab2, terminalTab3, terminalTab4, terminalTab5
    case terminalTab6, terminalTab7, terminalTab8, terminalTab9

    /// Výběr záložky terminálu podle čísla, v pořadí 1–9.
    static let terminalTabs: [Command] = [.terminalTab1, .terminalTab2, .terminalTab3, .terminalTab4, .terminalTab5,
                                          .terminalTab6, .terminalTab7, .terminalTab8, .terminalTab9]

    /// Číslo záložky terminálu, kterou příkaz vybírá (9 = poslední); nil = jiný příkaz.
    var terminalTabNumber: Int? {
        Command.terminalTabs.firstIndex(of: self).map { $0 + 1 }
    }

    /// Funguje příkaz i při terminálu roztaženém na celé okno? Ostatní příkazy
    /// pracují s panely, které tehdy nejsou vidět – jejich klávesy dostane terminál.
    var worksInFullTerminal: Bool {
        switch self {
        case .terminalFull, .terminalNewTab, .terminalCloseTab, .terminalNextTab, .terminalPreviousTab, .newWindow:
            return true
        default:
            return terminalTabNumber != nil
        }
    }

    /// Ovládání terminálu: s fokusem v řádku terminálu dostane příkaz i klávesy,
    /// které jinak patří shellu (⌃Tab, ⌃↩, ⌥⌘←/→).
    var worksInTerminalLine: Bool {
        // Terminálové příkazy z celého okna (bez Nového okna) a přepnutí fokusu / vložení jména.
        (worksInFullTerminal && self != .newWindow) || ignoresTextEditing
    }

    /// Příkaz se spustí i v textovém poli (úprava cesty, terminál), přestože jeho
    /// zkratka (⌘Tab, ⌃↩) jinak patří psaní – jako dřívější pevné klávesy.
    var ignoresTextEditing: Bool {
        self == .toggleTerminalFocus || self == .insertNameToTerminal
    }

    /// Pohyb a označování v panelu: zkratka platí jen s fokusem v panelu
    /// (v terminálu a v textovém poli patří klávesa jim).
    var needsPanelFocus: Bool {
        switch self {
        case .openItem, .launchItem, .firstItem, .lastItem, .toggleMark, .insertLeftPath, .insertRightPath:
            return true
        default:
            return false
        }
    }

    /// Příkaz potřebuje víc než jednu záložku terminálu (zavření, přepnutí).
    var needsTerminalTabs: Bool {
        self == .terminalCloseTab || self == .terminalNextTab || self == .terminalPreviousTab
    }

    /// Režim zobrazení, který příkaz nastavuje (nil = příkaz není volba režimu).
    var viewMode: ViewMode? {
        switch self {
        case .viewBrief: return .brief
        case .viewDetailed: return .detailed
        case .viewIcons: return .icons
        case .viewThumbnails: return .thumbnails
        case .viewTiles: return .tiles
        case .viewTypes: return .types
        default: return nil
        }
    }
}

/// Tlačítko lišty s ikonou SF Symbol a tooltipem; rozměry a velikost symbolu
/// podle písma a ikon okna (applyWindowFont).
private final class ToolButton: NSButton {
    private var widthConstraint: NSLayoutConstraint!
    private var heightConstraint: NSLayoutConstraint!

    /// - Parameters:
    ///   - symbol: jméno symbolu SF
    ///   - tip: nápověda (i popis pro zpřístupnění)
    ///   - target: cíl akce
    ///   - action: akce tlačítka
    ///   - tag: tag tlačítka (index příkazu lišty)
    convenience init(symbol: String, tip: String, target: AnyObject, action: Selector, tag: Int) {
        self.init(image: NSImage(systemSymbolName: symbol, accessibilityDescription: tip) ?? NSImage(),
                  target: target, action: action)
        bezelStyle = .texturedRounded
        isBordered = false
        toolTip = tip
        self.tag = tag
        imageScaling = .scaleProportionallyDown
        translatesAutoresizingMaskIntoConstraints = false
        widthConstraint = widthAnchor.constraint(equalToConstant: 26)
        heightConstraint = heightAnchor.constraint(equalToConstant: 22)
        NSLayoutConstraint.activate([widthConstraint, heightConstraint])
        applyWindowFont()
    }

    /// Rozměry tlačítka (původně 26 × 22) a symbol podle měřítka okna.
    func applyWindowFont() {
        widthConstraint.constant = WindowFont.scaled(26)
        heightConstraint.constant = WindowFont.scaled(22)
        symbolConfiguration = WindowFont.symbolConfiguration
    }
}

/// Svislý/vodorovný oddělovač v liště; délka podle měřítka okna.
private final class ToolSeparator: NSBox {
    private var lengthConstraint: NSLayoutConstraint!

    /// - Parameter vertical: svislý oddělovač (ve vodorovné liště)
    convenience init(vertical: Bool) {
        self.init(frame: .zero)
        boxType = .separator
        translatesAutoresizingMaskIntoConstraints = false
        lengthConstraint = vertical ? heightAnchor.constraint(equalToConstant: 18) : widthAnchor.constraint(equalToConstant: 18)
        lengthConstraint.isActive = true
        applyWindowFont()
    }

    /// Délka oddělovače (původně 18) podle měřítka okna.
    func applyWindowFont() {
        lengthConstraint.constant = WindowFont.scaled(18)
    }
}

/// Podklad plochého tlačítka lišty (F-klávesy, záložky terminálu): zaoblený
/// rámeček s výplní.
/// - Parameters:
///   - bounds: plocha tlačítka
///   - highlighted: zvýrazněné tlačítko (stisknuté, vybraná záložka)
func drawBarButtonBackground(in bounds: NSRect, highlighted: Bool) {
    let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 3, yRadius: 3)
    // Neprůhledné barvy (controlColor je v tmavém režimu poloprůhledná a splývá s textem).
    (highlighted ? NSColor.selectedContentBackgroundColor : NSColor.unemphasizedSelectedContentBackgroundColor).setFill()
    path.fill()
    NSColor.separatorColor.setStroke()
    path.stroke()
}

/// Text plochého tlačítka lišty: tučný začátek (číslo klávesy, pořadí záložky)
/// a popisek běžným písmem.
/// - Parameters:
///   - prefix: tučná část
///   - title: popisek (může být prázdný)
///   - color: barva textu
func barButtonLabel(prefix: String, title: String, color: NSColor) -> NSAttributedString {
    let text = NSMutableAttributedString(string: prefix, attributes: [.font: WindowFont.bold(11),
                                                                      .foregroundColor: color])
    if !title.isEmpty {
        text.append(NSAttributedString(string: " " + title, attributes: [.font: WindowFont.regular(11),
                                                                         .foregroundColor: color]))
    }
    return text
}

/// Lišta s tlačítky příkazů (horní vodorovná nebo prostřední svislá).
final class CommandBar: NSView {
    /// Položka lišty: příkaz s ikonou a popisem, nil = oddělovač.
    typealias Entry = (command: Command, symbol: String, tip: String)?

    private let stack = NSStackView()
    private var commands: [Command] = []
    var onCommand: ((Command) -> Void)?
    /// Šířka svislé lišty (mění ji setCollapsed) a výška vodorovné.
    private var widthConstraint: NSLayoutConstraint?
    private var heightConstraint: NSLayoutConstraint?
    /// Šířka sbalené svislé lišty (jen dělicí pruh).
    private static let collapsedWidth: CGFloat = 5
    /// Šířka svislé lišty s ikonami (původně 30) a výška vodorovné (původně 28)
    /// podle měřítka okna.
    private static var verticalWidth: CGFloat { WindowFont.scaled(30) }
    private static var horizontalHeight: CGFloat { WindowFont.scaled(28) }

    init(entries: [Entry], vertical: Bool) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = vertical ? .vertical : .horizontal
        stack.spacing = 1
        stack.alignment = vertical ? .centerX : .centerY
        stack.translatesAutoresizingMaskIntoConstraints = false
        // Tlačítka v pořadí; tag = index do pole příkazů.
        for entry in entries {
            if let entry {
                let button = ToolButton(symbol: entry.symbol, tip: entry.tip, target: self,
                                        action: #selector(buttonClicked(_:)), tag: commands.count)
                commands.append(entry.command)
                stack.addArrangedSubview(button)
            } else {
                stack.addArrangedSubview(ToolSeparator(vertical: !vertical))
            }
        }
        addSubview(stack)
        if vertical {
            let width = widthAnchor.constraint(equalToConstant: CommandBar.verticalWidth)
            widthConstraint = width
            NSLayoutConstraint.activate([
                stack.topAnchor.constraint(equalTo: topAnchor, constant: 22),
                stack.centerXAnchor.constraint(equalTo: centerXAnchor),
                width,
            ])
        } else {
            let height = heightAnchor.constraint(equalToConstant: CommandBar.horizontalHeight)
            heightConstraint = height
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
                stack.centerYAnchor.constraint(equalTo: centerYAnchor),
                height,
            ])
        }
    }

    /// Změnilo se měřítko okna: tlačítka, oddělovače a rozměr lišty.
    func applyWindowFont() {
        for view in stack.arrangedSubviews {
            (view as? ToolButton)?.applyWindowFont()
            (view as? ToolSeparator)?.applyWindowFont()
        }
        heightConstraint?.constant = CommandBar.horizontalHeight
        // Sbalenou lištu poznáme podle skrytých tlačítek.
        setCollapsed(stack.isHidden)
    }

    required init?(coder: NSCoder) {
        fatalError(tr("Není podporováno"))
    }

    @objc private func buttonClicked(_ sender: NSButton) {
        onCommand?(commands[sender.tag])
    }

    /// Sbalí svislou lištu na úzký dělicí pruh bez ikon (nebo ji obnoví).
    func setCollapsed(_ collapsed: Bool) {
        stack.isHidden = collapsed
        widthConstraint?.constant = collapsed ? CommandBar.collapsedWidth : CommandBar.verticalWidth
    }

    /// Změní ikonu tlačítka příkazu (např. oko / přeškrtnuté oko u skrytých souborů).
    func setSymbol(_ symbol: String, for command: Command) {
        guard let index = commands.firstIndex(of: command) else { return }
        let button = stack.arrangedSubviews.compactMap { $0 as? NSButton }.first { $0.tag == index }
        button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    }
}

/// Výška lišty disků a lišty F-kláves (původně 24 bodů pro písmo 11 pt).
private var barHeight: CGFloat { WindowFont.height(24, baseSize: 11) }

/// Lišta disků: místa z nabídky disků kromě serverů (disky, vlastní adresáře)
/// v jejím pořadí a bez skrytých, na konci tlačítko FTP/SFTP serverů.
final class DriveBar: NSView {
    private let stack = NSStackView()
    /// Místa na liště (index = tag tlačítka).
    private(set) var places: [Place] = []
    var onPlace: ((Place) -> Void)?
    /// Příkaz tlačítka na konci lišty (FTP/SFTP servery, Síť).
    var onCommand: ((Command) -> Void)?
    /// Otevření dialogu „Upravit nabídku disků“ (kontextové menu).
    var onEditPlaces: (() -> Void)?
    /// Výška lišty (roste s písmem okna).
    private var heightConstraint: NSLayoutConstraint!

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .horizontal
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        let height = heightAnchor.constraint(equalToConstant: barHeight)
        heightConstraint = height
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            height,
        ])
        refresh()
        // Připojení/odpojení svazku a změna nabídky disků lištu obnoví.
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(placesChanged(_:)), name: NSWorkspace.didMountNotification, object: nil)
        center.addObserver(self, selector: #selector(placesChanged(_:)), name: NSWorkspace.didUnmountNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(placesChanged(_:)),
                                               name: PlaceStore.changed, object: nil)
    }

    required init?(coder: NSCoder) {
        fatalError(tr("Není podporováno"))
    }

    @objc private func placesChanged(_ notification: Notification) {
        refresh()
    }

    /// Změnilo se písmo okna: nová výška lišty a tlačítka s novým písmem.
    func applyWindowFont() {
        heightConstraint.constant = barHeight
        refresh()
    }

    /// Načte zobrazená místa s cestou na disku (bez serverů a nepřipojených
    /// sdílených složek) a znovu sestaví tlačítka; na konci tlačítka FTP/SFTP a Síť.
    func refresh() {
        places = PlaceStore.visiblePlaces().filter { $0.path != nil }
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (index, place) in places.enumerated() {
            let button = addButton(title: place.title, image: place.icon, action: #selector(placeClicked(_:)),
                                   toolTip: tr("%@ – pravým tlačítkem změníte pořadí nebo položku skryjete", place.detail))
            button.tag = index
            button.menu = contextMenu(for: index)
        }
        let commands: [(String, String, Command, String)] = [
            ("FTP/SFTP", "network", .connect, tr("FTP/SFTP servery – přidat, upravit, připojit (F11)")),
            (tr("Síť"), NetworkShare.symbolName, .network, tr("Síť – sdílené složky Windows: přidat, upravit, připojit (⇧F11)")),
        ]
        for (title, symbol, command, toolTip) in commands {
            let button = addButton(title: title, image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil),
                                   action: #selector(commandClicked(_:)), toolTip: toolTip)
            button.tag = Command.allCases.firstIndex(of: command) ?? 0
        }
    }

    /// Přidá na lištu ploché tlačítko s ikonou a malým písmem.
    /// - Parameters:
    ///   - title: popisek
    ///   - image: ikona vlevo od popisku
    ///   - action: akce tlačítka (cílem je lišta)
    ///   - toolTip: nápověda
    @discardableResult
    private func addButton(title: String, image: NSImage?, action: Selector, toolTip: String) -> NSButton {
        let button = NSButton(title: title, image: WindowFont.icon(image) ?? NSImage(), target: self, action: action)
        button.bezelStyle = .texturedRounded
        button.isBordered = false
        button.imagePosition = .imageLeading
        button.font = WindowFont.regular(11)
        button.toolTip = toolTip
        stack.addArrangedSubview(button)
        return button
    }

    /// Kontextové menu tlačítka: změna pořadí, skrytí, úprava nabídky disků.
    private func contextMenu(for index: Int) -> NSMenu {
        let menu = NSMenu()
        let front = NSMenuItem(title: tr("Na první místo"), action: #selector(moveToFrontSelected(_:)), keyEquivalent: "")
        front.target = self
        front.tag = index
        front.isEnabled = index > 0
        menu.addItem(front)
        for (title, target) in [(tr("Posunout doleva"), index - 1), (tr("Posunout doprava"), index + 1)] {
            let item = NSMenuItem(title: title, action: #selector(swapSelected(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = [index, target]
            item.isEnabled = target >= 0 && target < places.count
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let hide = NSMenuItem(title: tr("Skrýt"), action: #selector(hideSelected(_:)), keyEquivalent: "")
        hide.target = self
        hide.tag = index
        menu.addItem(hide)
        let edit = NSMenuItem(title: tr("Upravit nabídku disků…"), action: #selector(editSelected(_:)), keyEquivalent: "")
        edit.target = self
        menu.addItem(edit)
        menu.autoenablesItems = false
        return menu
    }

    @objc private func moveToFrontSelected(_ sender: NSMenuItem) {
        PlaceStore.moveToFront(places[sender.tag].key)
    }

    /// Posun na liště = prohození se sousedním tlačítkem v celkovém pořadí míst.
    @objc private func swapSelected(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [Int], pair.count == 2 else { return }
        PlaceStore.swap(places[pair[0]].key, places[pair[1]].key)
    }

    @objc private func hideSelected(_ sender: NSMenuItem) {
        PlaceStore.setHidden(places[sender.tag].key, true)
    }

    @objc private func editSelected(_ sender: Any?) {
        onEditPlaces?()
    }

    @objc private func placeClicked(_ sender: NSButton) {
        onPlace?(places[sender.tag])
    }

    /// Tlačítko příkazu (tag = index příkazu v Command.allCases).
    @objc private func commandClicked(_ sender: NSButton) {
        onCommand?(Command.allCases[sender.tag])
    }
}

/// Spodní lišta F-kláves; popisky odpovídají drženým modifikátorům.
final class FunctionKeyBar: NSView {
    /// Sada modifikátorů lišty (jako Salamander: žádný, Shift, Ctrl, Alt; na
    /// Macu navíc ⌘). ⌃ a ⌘ mají vlastní vrstvy – lišta ukazuje jen to, co
    /// držený modifikátor s F-klávesou opravdu spustí.
    enum Layer: CaseIterable {
        case plain, shift, control, command, option

        /// Modifikátor, který vrstvu vyvolá.
        var modifiers: NSEvent.ModifierFlags {
            switch self {
            case .plain: return []
            case .shift: return .shift
            case .control: return .control
            case .command: return .command
            case .option: return .option
            }
        }
    }

    /// Příkazy F1–F12 vrstvy podle platných klávesových zkratek (Nastavení › Klávesnice).
    static func entries(for layer: Layer) -> [Command?] {
        (1...12).map { KeyBindings.functionKeyCommand(number: $0, modifiers: layer.modifiers) }
    }

    private var buttons: [FunctionKeyButton] = []
    private(set) var currentLayer: Layer = .plain
    var onCommand: ((Command) -> Void)?
    /// Pozorovatel změny zkratek (odhlásí se se zánikem lišty – oken může být víc).
    private var bindingsObserver: NSObjectProtocol?
    /// Výška lišty (roste s písmem okna).
    private var heightConstraint: NSLayoutConstraint!

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.distribution = .fillEqually
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        for index in 0..<12 {
            let button = FunctionKeyButton(number: index + 1)
            button.onClick = { [weak self] in self?.keyClicked(index) }
            stack.addArrangedSubview(button)
            buttons.append(button)
        }
        addSubview(stack)
        let height = heightAnchor.constraint(equalToConstant: barHeight)
        heightConstraint = height
        NSLayoutConstraint.activate([
            height,
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
        ])
        setLayer(.plain)
        // Změna zkratek v Nastavení přepíše popisky lišty.
        bindingsObserver = NotificationCenter.default.addObserver(forName: KeyBindings.changed, object: nil,
                                                                  queue: .main) { [weak self] _ in
            guard let self else { return }
            self.setLayer(self.currentLayer)
        }
    }

    deinit {
        if let bindingsObserver { NotificationCenter.default.removeObserver(bindingsObserver) }
    }

    required init?(coder: NSCoder) {
        fatalError(tr("Není podporováno"))
    }

    /// Změnilo se písmo okna: nová výška lišty a překreslení popisků.
    func applyWindowFont() {
        heightConstraint.constant = barHeight
        buttons.forEach { $0.needsDisplay = true }
    }

    /// Přepne popisky podle modifikátorů (volá monitor flagsChanged).
    func update(modifiers: NSEvent.ModifierFlags) {
        // Vrstva držená právě jedním modifikátorem; kombinace nechávají základní.
        let flags = Shortcut.relevantModifiers(modifiers)
        let layer = Layer.allCases.first { $0.modifiers == flags } ?? .plain
        // Překreslit jen při změně vrstvy (flagsChanged chodí i pro Caps Lock, fn…).
        if layer != currentLayer { setLayer(layer) }
    }

    private func setLayer(_ newLayer: Layer) {
        currentLayer = newLayer
        let entries = FunctionKeyBar.entries(for: newLayer)
        for (index, button) in buttons.enumerated() {
            button.title = entries[index]?.shortTitle ?? ""
            button.isEnabled = entries[index] != nil
        }
    }

    private func keyClicked(_ index: Int) {
        guard let command = FunctionKeyBar.entries(for: currentLayer)[index] else { return }
        onCommand?(command)
    }
}

/// Ploché tlačítko lišty F-kláves: tučné číslo klávesy + popisek (jako Salamander).
final class FunctionKeyButton: NSView {
    private let number: Int
    var onClick: (() -> Void)?
    var title = "" {
        didSet { needsDisplay = true }
    }
    var isEnabled = true {
        didSet { needsDisplay = true }
    }
    /// Stisknuté tlačítko (během držení myši).
    private var pressed = false {
        didSet { needsDisplay = true }
    }

    init(number: Int) {
        self.number = number
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) {
        fatalError(tr("Není podporováno"))
    }

    /// Rámeček, výplň a text; nepoužitá klávesa má jen šedé číslo.
    override func draw(_ dirtyRect: NSRect) {
        drawBarButtonBackground(in: bounds, highlighted: pressed)
        let textColor: NSColor = pressed ? .white : (isEnabled ? .labelColor : .tertiaryLabelColor)
        let text = barButtonLabel(prefix: "F\(number)", title: title, color: textColor)
        let size = text.size()
        text.draw(at: NSPoint(x: 5, y: (bounds.height - size.height) / 2))
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        pressed = true
    }

    /// Klik platí, jen když se myš pustí nad tlačítkem.
    override func mouseUp(with event: NSEvent) {
        guard pressed else { return }
        pressed = false
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
            onClick?()
        }
    }
}

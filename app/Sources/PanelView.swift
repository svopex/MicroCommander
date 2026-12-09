// SPDX-FileCopyrightText: 2026 Open Samandarin Authors
// SPDX-License-Identifier: GPL-2.0-or-later

// Vizuál panelu ve stylu Salamandera: řádek adresáře (Directory Line)
// s tlačítkem disku a volným místem, tabulka (Jméno/Přípona/Velikost/
// Datum/Čas/Atr) s kurzorem odděleným od označení a informační řádek.

import AppKit
import UniformTypeIdentifiers

/// Obsluha kláves a myši tabulky – implementuje hlavní okno.
protocol PanelInputHandler: AnyObject {
    /// Stisk klávesy v tabulce panelu; true = zpracováno.
    func panelView(_ view: PanelView, keyDown event: NSEvent) -> Bool
    /// Otevření položky (dvojklik).
    func panelView(_ view: PanelView, openRow row: Int)
    /// Kontextové menu pro řádek.
    func panelView(_ view: PanelView, menuForRow row: Int) -> NSMenu?
    /// Menu disků (tlačítko na řádku adresáře).
    func panelViewShowDriveChooser(_ view: PanelView, anchor: NSView)
    /// Příkaz vyvolaný z pohledu panelu (např. ⌘A přes Označit › Označit vše).
    func panelView(_ view: PanelView, perform command: Command)
    /// Soubory přetažené do panelu z jiné aplikace nebo z jiného panelu (cesty
    /// na lokálním disku).
    /// - Parameters:
    ///   - paths: tažené soubory a adresáře
    ///   - directory: cílový adresář uvnitř VFS panelu (adresář panelu, nebo
    ///     podadresář, na který se pustilo)
    ///   - move: přesunout místo kopírování
    func panelView(_ view: PanelView, dropFiles paths: [String], into directory: String, move: Bool)
}

/// Celý panel: řádek adresáře + tabulka + informační řádek.
final class PanelView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    let panel: PanelController
    let tableView = SalTableView()
    /// Mřížka pro režimy Stručný / Ikony / Miniatury / Dlaždice.
    let gridView = FileGridView()
    let scrollView = NSScrollView()
    let directoryLine = DirectoryLineView()
    let infoLine = InfoLineView()
    weak var inputHandler: PanelInputHandler?
    /// Tažení probíhající nad panelem; zjišťuje se při vstupu tažení, ne při
    /// každém pohybu myši (viz DragContent).
    private var dragContent = DragContent()
    /// Rámeček řádku adresáře, do kterého se tažené položky pustí.
    private let dropHighlight = DropHighlightView()
    /// Hlídání kláves ⌥ / ⌘ / ⌃ během tažení z panelu (viz DragModifierWatcher).
    private var dragModifierWatcher: DragModifierWatcher?
    /// Právě držené klávesy pro tažení nad panelem (self-test dosazuje vlastní stav).
    var dragModifiers: () -> NSEvent.ModifierFlags = { NSEvent.modifierFlags }

    /// Režim zobrazení panelu (⌥1–⌥6); Podrobný a Typy = tabulka, jinak mřížka.
    var viewMode: ViewMode = .detailed {
        didSet {
            if oldValue != viewMode { applyViewMode() }
        }
    }

    /// Pohled, který přijímá klávesy (tabulka nebo mřížka podle režimu).
    var focusView: NSView {
        viewMode.usesTable ? tableView : gridView
    }

    init(panel: PanelController) {
        self.panel = panel
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        panel.view = self
        buildTable()
        buildLayout()
        gridView.owner = self
        // Příjem souborů přetažených z jiných aplikací: soubory na disku (Finder)
        // i přislíbené soubory (Mail, Fotky, prohlížeč). Registruje se celý panel,
        // přetažení tak platí nad tabulkou, mřížkou i řádkem adresáře.
        registerForDraggedTypes([.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
        directoryLine.onDriveButton = { [weak self] button in
            guard let self else { return }
            self.inputHandler?.panelViewShowDriveChooser(self, anchor: button)
        }
        directoryLine.onActivate = { [weak self] in
            guard let self else { return }
            self.panel.delegate?.panelWantsActivation(self.panel)
        }
        directoryLine.onPathEntered = { [weak self] text in
            guard let self else { return }
            self.panel.goToTypedPath(text)
            self.window?.makeFirstResponder(self.focusView)
        }
        directoryLine.onEditCancelled = { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self.focusView)
        }
    }

    required init?(coder: NSCoder) {
        fatalError(tr("Není podporováno"))
    }

    // MARK: - Sestavení

    /// Sloupce tabulky podle výchozího „Detailed“ pohledu Salamandera.
    private func buildTable() {
        let columns: [(String, String, CGFloat, CGFloat)] = [
            (ColumnID.name, tr("Jméno"), 200, 80),
            (ColumnID.ext, trc("column", "Přípona"), 50, 30),
            (ColumnID.type, tr("Typ"), 130, 50),
            (ColumnID.size, tr("Velikost"), Self.sizeColumnWidth, 40),
            (ColumnID.date, tr("Datum"), 76, 50),
            (ColumnID.time, tr("Čas"), 58, 40),
            (ColumnID.attr, tr("Atr"), 34, 24),
        ]
        for (identifier, title, width, minWidth) in columns {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier))
            column.title = title
            column.width = width
            column.minWidth = minWidth
            baseColumnWidths[identifier] = width
            // Jméno se roztahuje, ostatní sloupce drží šířku.
            column.resizingMask = identifier == ColumnID.name ? [.autoresizingMask, .userResizingMask] : [.userResizingMask]
            if identifier == ColumnID.size {
                column.headerCell.alignment = .right
            }
            // Sloupec Typ je vidět jen v režimu Typy.
            column.isHidden = identifier == ColumnID.type
            tableView.addTableColumn(column)
        }
        tableView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        tableView.headerView = NSTableHeaderView()
        tableView.rowHeight = PanelFont.rowHeight
        fitFixedColumns()
        tableView.intercellSpacing = NSSize(width: 4, height: 0)
        tableView.selectionHighlightStyle = .none
        tableView.allowsColumnReordering = false
        tableView.allowsEmptySelection = true
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.gridStyleMask = []
        tableView.focusRingType = .none
        tableView.style = .plain
        tableView.dataSource = self
        tableView.delegate = self
        tableView.owner = self

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = false
        scrollView.borderType = .noBorder
        applyBackgroundColor()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        updateSortIndicator()
    }

    /// Rozvržení: řádek adresáře nahoře, informační řádek dole.
    private func buildLayout() {
        addSubview(directoryLine)
        addSubview(scrollView)
        addSubview(infoLine)
        NSLayoutConstraint.activate([
            directoryLine.topAnchor.constraint(equalTo: topAnchor),
            directoryLine.leadingAnchor.constraint(equalTo: leadingAnchor),
            directoryLine.trailingAnchor.constraint(equalTo: trailingAnchor),
            directoryLineHeight,
            scrollView.topAnchor.constraint(equalTo: directoryLine.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            infoLine.topAnchor.constraint(equalTo: scrollView.bottomAnchor),
            infoLine.leadingAnchor.constraint(equalTo: leadingAnchor),
            infoLine.trailingAnchor.constraint(equalTo: trailingAnchor),
            infoLine.bottomAnchor.constraint(equalTo: bottomAnchor),
            infoLineHeight,
        ])
    }

    // MARK: - Režim zobrazení

    /// Přepne obsah scroll view mezi tabulkou a mřížkou a zachová fokus i kurzor.
    private func applyViewMode() {
        let hadFocus = window?.firstResponder === tableView || window?.firstResponder === gridView
        if let typeColumn = tableView.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(ColumnID.type)) {
            typeColumn.isHidden = viewMode != .types
        }
        if viewMode.usesTable {
            scrollView.documentView = tableView
            scrollView.hasHorizontalScroller = false
            scrollView.hasVerticalScroller = true
        } else {
            gridView.mode = viewMode
            scrollView.documentView = gridView
            // Stručný režim teče do sloupců → vodorovné posouvání, ostatní svislé.
            scrollView.hasHorizontalScroller = viewMode == .brief
            scrollView.hasVerticalScroller = viewMode != .brief
        }
        reloadTable()
        scrollCursorVisible()
        if hadFocus {
            window?.makeFirstResponder(focusView)
        }
    }

    /// Při změně velikosti panelu se mřížka přepočítá (počet sloupců/řádků).
    override func layout() {
        super.layout()
        if !viewMode.usesTable {
            gridView.relayout()
        }
    }

    // MARK: - Společná obsluha vstupu (tabulka i mřížka)

    /// Systémové příkazy „začátek/konec dokumentu“ (Home/End přemapované klávesnicí,
    /// ⌘↑/⌘↓ v některých rozloženích): kurzor na první („..“) / poslední položku,
    /// varianty „AndModifySelection“ s označením rozsahu.
    static let edgeCommands: [Selector: (first: Bool, extend: Bool)] = [
        #selector(NSResponder.scrollToBeginningOfDocument(_:)): (true, false),
        #selector(NSResponder.moveToBeginningOfDocument(_:)): (true, false),
        #selector(NSResponder.scrollToEndOfDocument(_:)): (false, false),
        #selector(NSResponder.moveToEndOfDocument(_:)): (false, false),
        #selector(NSResponder.moveToBeginningOfDocumentAndModifySelection(_:)): (true, true),
        #selector(NSResponder.moveToEndOfDocumentAndModifySelection(_:)): (false, true),
    ]

    /// Klávesa v tabulce/mřížce: nejdřív obsluha panelu, nezpracované projdou
    /// převodem na příkazy (interpretKeyEvents → doCommand) místo výchozí obsluhy
    /// NSTableView, která by u Home/End jen posunula obsah bez kurzoru.
    func handleKeyDown(_ event: NSEvent, in responder: NSResponder) {
        if inputHandler?.panelView(self, keyDown: event) != true {
            responder.interpretKeyEvents([event])
        }
    }

    /// Příkaz z interpretKeyEvents; true = zpracováno (začátek/konec dokumentu).
    func handleCommand(_ selector: Selector) -> Bool {
        guard let edge = PanelView.edgeCommands[selector] else { return false }
        moveCursorToEdge(first: edge.first, extend: edge.extend)
        return true
    }

    /// Klik na položku: kurzor; ⌘-klik přepne označení; ⇧-klik označí rozsah od
    /// `anchor`; dvojklik otevře. `index` nil = klik mimo položky.
    func handleClick(index: Int?, event: NSEvent, anchor: inout Int, in view: NSView) {
        view.window?.makeFirstResponder(view)
        panel.delegate?.panelWantsActivation(panel)
        guard let index else { return }
        panel.endQuickSearch()
        if event.modifierFlags.contains(.command) {
            panel.toggleMark(row: index)
            anchor = index
        } else if event.modifierFlags.contains(.shift) {
            panel.setMarkRange(from: anchor, to: index, true)
        } else {
            anchor = index
        }
        panel.setCursor(index)
        if event.clickCount == 2 && !event.modifierFlags.contains(.command) {
            inputHandler?.panelView(self, openRow: index)
        }
    }

    // MARK: - Přejmenování přímo v panelu

    /// Editační pole přejmenování a jeho dokončení (nil = žádné probíhá).
    private var renameField: NSTextField?
    private var renameCompletion: ((String?) -> Void)?

    /// Probíhá přejmenování přímo v panelu?
    var isRenaming: Bool { renameField != nil }

    /// Přejmenování položky pod kurzorem přímo v panelu (F2 / ⇧F6, bez dialogu):
    /// nad jménem se objeví editační pole, Enter potvrdí, Escape zruší, klik
    /// jinam potvrdí. U souboru je předvybrané jméno bez přípony.
    /// - Parameter completion: nové jméno, nil = zrušeno nebo beze změny
    func beginInlineRename(completion: @escaping (String?) -> Void) {
        finishInlineRename(commit: false)
        let row = panel.cursor
        guard row >= 0, row < panel.rows.count, !panel.rows[row].isParent else { return }
        let item = panel.rows[row].item
        // Pole přesně nad nakresleným jménem: v tabulce popisek buňky sloupce Jméno,
        // v mřížce obdélník jména podle režimu (stejný, jaký používá kreslení).
        let host = focusView
        var frame: NSRect
        if viewMode.usesTable {
            tableView.scrollRowToVisible(row)
            let column = tableView.column(withIdentifier: NSUserInterfaceItemIdentifier(ColumnID.name))
            let cell = tableView.frameOfCell(atColumn: column, row: row)
            if let label = (tableView.view(atColumn: column, row: row, makeIfNecessary: true) as? NSTableCellView)?.textField {
                frame = tableView.convert(label.frame, from: label.superview)
                frame.size.width = cell.maxX - frame.minX
            } else {
                frame = cell
            }
        } else {
            gridView.scrollToVisible(gridView.rect(for: row))
            frame = gridView.nameRect(for: row)
        }
        // Minimální šířka pro pohodlnou úpravu, výška aspoň jeden řádek pole.
        frame.size.width = max(frame.width, 160)
        frame = frame.insetBy(dx: 0, dy: min(0, (frame.height - 20) / 2))

        let field = NSTextField(frame: frame)
        field.stringValue = item.name
        field.font = PanelFont.regular
        field.focusRingType = .none
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.delegate = self
        host.addSubview(field)
        renameField = field
        // Dokončení porovná s původním jménem (nezávisle na kurzoru panelu).
        renameCompletion = { newName in
            completion(newName.flatMap { $0 != item.name ? $0 : nil })
        }
        window?.makeFirstResponder(field)
        // Předvýběr jména bez přípony (u adresáře celé jméno).
        if let editor = field.currentEditor() {
            selectBaseName(of: item.name, in: editor, wholeName: item.isDir)
        }
    }

    /// Ukončí přejmenování: commit předá nové jméno (pokud se změnilo), jinak nil.
    private func finishInlineRename(commit: Bool) {
        guard let field = renameField else { return }
        renameField = nil
        let completion = renameCompletion
        renameCompletion = nil
        let newName = field.stringValue.trimmingCharacters(in: .whitespaces)
        field.removeFromSuperview()
        window?.makeFirstResponder(focusView)
        completion?(commit && !newName.isEmpty ? newName : nil)
    }

    /// Zahájí přetažení souborů (Finder, Zprávy, Mail…): táhne označené položky,
    /// pokud je mezi nimi položka pod myší, jinak jen ji. Táhnout lze jen soubory
    /// z lokálního disku (archiv/FTP nemají cestu, kterou by cíl mohl otevřít).
    /// - Parameters:
    ///   - index: řádek, na kterém tažení začalo
    ///   - event: událost tažení myší
    ///   - view: pohled (tabulka / mřížka), ze kterého se táhne
    ///   - undoMarkToggle: stisk myši byl ⌘klik, který přepnul označení položky
    func beginFileDrag(index: Int, event: NSEvent, in view: NSView, undoMarkToggle: Bool) {
        guard index < panel.rows.count, !panel.rows[index].isParent else { return }
        // Tažení se stisknutým ⌘ znamená vynucený přesun, ne ⌘klik: označení,
        // které stisk myši na položce přepnul, se vrátí.
        if undoMarkToggle {
            panel.toggleMark(row: index)
        }
        let items = panel.isMarked(row: index) ? panel.markedItems : [panel.rows[index].item]
        let files = items.compactMap { item in panel.localPath(of: item.name).map { (item, $0) } }
        guard !files.isEmpty else {
            NSSound.beep()
            return
        }
        // Obrázky položek u kurzoru myši, mírně posunuté pod sebou. Skutečnou ikonu
        // souboru (dotaz na disk) mají jen první viditelné položky, ostatní ikonu
        // z cache podle přípony – tažení tisíců souborů tak nezdrží.
        let origin = view.convert(event.locationInWindow, from: nil)
        let size: CGFloat = 32
        let draggingItems = files.enumerated().map { offset, file -> NSDraggingItem in
            let (item, path) = file
            let dragItem = NSDraggingItem(pasteboardWriter: URL(fileURLWithPath: path) as NSURL)
            let image = offset < 6 ? NSWorkspace.shared.icon(forFile: path) : listIcon(for: item)
            let shift = CGFloat(min(offset, 5)) * 4
            dragItem.setDraggingFrame(NSRect(x: origin.x - size / 2 + shift, y: origin.y - size / 2 - shift,
                                             width: size, height: size), contents: image)
            return dragItem
        }
        view.beginDraggingSession(with: draggingItems, event: event, source: self)
    }

    /// Příkaz z menu doručený pohledu panelu přes responder chain
    /// (selectAll:/copy:/cut:/paste:).
    func performFromMenu(_ command: Command) {
        inputHandler?.panelView(self, perform: command)
    }

    /// Pravé tlačítko: kurzor na položku a kontextové menu operací.
    func handleContextMenu(index: Int?, in view: NSView) -> NSMenu? {
        view.window?.makeFirstResponder(view)
        if let index {
            panel.setCursor(index)
        }
        return inputHandler?.panelView(self, menuForRow: index ?? -1)
    }

    /// Pohled panelu dostal fokus → panel se stane aktivním.
    func handleBecameFirstResponder() {
        panel.delegate?.panelWantsActivation(panel)
    }

    /// Kurzor na první (obvykle „..“) / poslední položku; extend = označit rozsah.
    /// Společné pro všechny režimy zobrazení (Home/End, ⌥↑/⌥↓).
    func moveCursorToEdge(first: Bool, extend: Bool) {
        guard !panel.rows.isEmpty else { return }
        panel.endQuickSearch()
        let target = first ? 0 : panel.rows.count - 1
        if extend {
            panel.setMarkRange(from: panel.cursor, to: target, true)
        }
        panel.setCursor(target)
    }

    /// Nový adresář: mřížka zahodí miniatury předchozího.
    func directoryChanged() {
        gridView.clearThumbnails()
        // Sloupec Velikost se v novém adresáři vrátí na výchozí šířku
        // (a podle potřeby se znovu rozšíří při překreslení).
        sizeColumn?.width = Self.sizeColumnWidth
    }

    /// Výchozí šířky sloupců tabulky (při výchozím písmu panelu).
    private var baseColumnWidths: [String: CGFloat] = [:]

    /// Šířky sloupců Přípona, Typ, Datum, Čas a Atr podle písma panelu: Datum,
    /// Čas a Atr podle nejdelší hodnoty (formáty „d.M.yyyy“, „H:mm:ss“, „RHLE“),
    /// Přípona a Typ poměrem velikosti písma; nikdy užší než výchozí šířka.
    /// Velikost si šířku upravuje sama (fitSizeColumn).
    private func fitFixedColumns() {
        // Nejširší datum a čas stejnými funkcemi, jakými se kreslí; atributy
        // všechny, které skládá attributes(of:).
        let widest = DateComponents(calendar: .current, year: 2026, month: 12, day: 28, hour: 23, minute: 58, second: 58)
        let sampleTime = Int64(widest.date?.timeIntervalSince1970 ?? 0)
        let samples = [ColumnID.date: formatDay(sampleTime), ColumnID.time: formatTime(sampleTime), ColumnID.attr: "RHLE"]
        for column in tableView.tableColumns {
            let identifier = column.identifier.rawValue
            guard let base = baseColumnWidths[identifier],
                  identifier != ColumnID.name, identifier != ColumnID.size else { continue }
            let needed = samples[identifier].map(Self.cellWidth) ?? ceil(base * PanelFont.widthScale)
            column.width = max(base, needed)
        }
    }

    /// Šířka sloupce pro text: měří se tučným písmem označených řádků, plus okraje buňky.
    /// - Parameter text: nejdelší text sloupce
    private static func cellWidth(for text: String) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: PanelFont.bold]).width) + 10
    }

    /// Výchozí šířka sloupce Velikost.
    private static let sizeColumnWidth: CGFloat = 80

    /// Sloupec Velikost tabulky.
    private var sizeColumn: NSTableColumn? {
        tableView.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(ColumnID.size))
    }

    /// Rozšíří sloupec Velikost, aby se do něj vešlo celé nejdelší číslo
    /// (velké soubory i spočítané velikosti adresářů); nikdy ho nezužuje.
    func fitSizeColumn() {
        guard let column = sizeColumn else { return }
        // Nejdelší text má největší hodnota (číslice mají v písmu stejnou šířku).
        let largest = panel.rows.map { $0.item.isDir ? panel.dirSize(of: $0.item) ?? 0 : $0.item.size }.max() ?? 0
        let needed = Self.cellWidth(for: formatExactSize(largest))
        if needed > column.width {
            column.width = needed
        }
    }

    /// Cílový řádek pro směrovou klávesu podle rozvržení režimu
    /// (nil = klávesa v tomto režimu kurzorem nehýbe, např. ←/→ v Podrobném).
    func target(from cursor: Int, key: NavigationKey) -> Int? {
        if !viewMode.usesTable {
            return gridView.target(from: cursor, key: key)
        }
        let pageSize = max(1, Int(scrollView.contentView.bounds.height / tableView.rowHeight) - 1)
        switch key {
        case .up: return cursor - 1
        case .down: return cursor + 1
        case .pageUp: return cursor - pageSize
        case .pageDown: return cursor + pageSize
        case .left, .right: return nil
        }
    }

    // MARK: - Aktualizace z modelu

    /// Úplné překreslení (nový výpis, hromadné označení).
    func reloadTable() {
        if viewMode.usesTable {
            fitSizeColumn()
            tableView.reloadData()
        } else {
            gridView.relayout()
        }
        refreshAppearance()
    }

    /// Změnilo se zjištěné šifrování archivů: stačí překreslit dotčené řádky
    /// (místo pro odznak ve Stručném režimu mřížka vyhradila předem).
    /// - Parameter indexes: řádky, u nichž se šifrování změnilo
    func encryptionInfoChanged(_ indexes: [Int]) {
        refreshRows(indexes)
    }

    /// Překreslí jen dané řádky (pohyb kurzoru, označení jedné položky).
    func refreshRows(_ indexes: [Int]) {
        let valid = indexes.filter { $0 >= 0 && $0 < panel.rows.count }
        guard !valid.isEmpty else { return }
        if !viewMode.usesTable {
            gridView.refresh(valid)
            return
        }
        tableView.reloadData(forRowIndexes: IndexSet(valid), columnIndexes: IndexSet(0..<tableView.numberOfColumns))
        for row in valid {
            if let rowView = tableView.rowView(atRow: row, makeIfNecessary: false) as? SalRowView {
                configure(rowView, row: row)
            }
        }
    }

    /// Otevře menu disků u tlačítka na řádku adresáře (⌥F1 / ⌥F2).
    func showDriveMenu() {
        directoryLine.onDriveButton?(directoryLine.driveButton)
    }

    /// Posune tabulku, aby byl kurzor vidět.
    func scrollCursorVisible() {
        guard panel.cursor >= 0, panel.cursor < panel.rows.count else { return }
        if viewMode.usesTable {
            tableView.scrollRowToVisible(panel.cursor)
        } else {
            gridView.scrollToIndex(panel.cursor)
        }
    }

    /// Nové barevné schéma: pozadí tabulky a všechny položky (řádek adresáře
    /// přebarví refreshAppearance v reloadTable).
    func applyColorScheme() {
        applyBackgroundColor()
        reloadTable()
    }

    /// Výšky řádku adresáře (původně 20) a informačního řádku (19) podle písma okna.
    private static var directoryLineHeightValue: CGFloat { WindowFont.height(20, baseSize: 12) }
    private static var infoLineHeightValue: CGFloat { WindowFont.height(19, baseSize: 11) }
    private lazy var directoryLineHeight = directoryLine.heightAnchor.constraint(equalToConstant: Self.directoryLineHeightValue)
    private lazy var infoLineHeight = infoLine.heightAnchor.constraint(equalToConstant: Self.infoLineHeightValue)

    /// Změnilo se písmo okna: písma a výšky řádku adresáře a informačního řádku.
    func applyWindowFont() {
        directoryLine.applyWindowFont()
        infoLine.applyWindowFont()
        directoryLineHeight.constant = Self.directoryLineHeightValue
        infoLineHeight.constant = Self.infoLineHeightValue
    }

    /// Změnilo se písmo panelu: nová výška řádků a překreslení (mřížka jména
    /// přeměří sama – písmo je součástí klíče její cache).
    func applyPanelFont() {
        tableView.rowHeight = PanelFont.rowHeight
        fitFixedColumns()
        reloadTable()
    }

    /// Pozadí tabulky a plochy pod posledním řádkem podle schématu.
    private func applyBackgroundColor() {
        tableView.backgroundColor = PanelColors.current.itemBackground
        scrollView.backgroundColor = PanelColors.current.itemBackground
    }

    /// Aktivní/neaktivní vzhled (řádek adresáře, kurzor).
    func refreshAppearance() {
        directoryLine.isActive = panel.isActive
        gridView.needsDisplay = true
        tableView.enumerateAvailableRowViews { rowView, row in
            if let rowView = rowView as? SalRowView {
                self.configure(rowView, row: row)
            }
        }
        refreshRows([panel.cursor])
    }

    /// Indikátor řazení v záhlaví sloupce.
    func updateSortIndicator() {
        let sortColumn: String
        switch panel.sortKey {
        case .name: sortColumn = ColumnID.name
        case .ext: sortColumn = ColumnID.ext
        case .size: sortColumn = ColumnID.size
        case .time: sortColumn = ColumnID.date
        }
        let image = NSImage(systemSymbolName: panel.sortAscending ? "chevron.up" : "chevron.down",
                            accessibilityDescription: nil)
        for column in tableView.tableColumns {
            tableView.setIndicatorImage(column.identifier.rawValue == sortColumn ? image : nil, in: column)
        }
    }

    /// Nastaví stav vykreslení řádku (kurzor, aktivní panel).
    private func configure(_ rowView: SalRowView, row: Int) {
        rowView.isCursor = row == panel.cursor
        rowView.isMarked = panel.isMarked(row: row)
        rowView.panelActive = panel.isActive
        rowView.needsDisplay = true
    }

    // MARK: - NSTableViewDataSource / Delegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        panel.rows.count
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView = SalRowView()
        configure(rowView, row: row)
        return rowView
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < panel.rows.count, let tableColumn else { return nil }
        let identifier = tableColumn.identifier
        let cell = (tableView.makeView(withIdentifier: identifier, owner: self) as? FileCellView)
            ?? FileCellView(withIcon: identifier.rawValue == ColumnID.name, identifier: identifier)
        let entry = panel.rows[row]
        let item = entry.item

        // Barva textu podle schématu (kurzor, označení, skryté ztlumeně).
        let onCursor = row == panel.cursor && panel.isActive
        let marked = panel.isMarked(row: row)
        let color = PanelColors.current.text(marked: marked, onActiveCursor: onCursor,
                                             hidden: item.isHidden && !entry.isParent)

        var text = ""
        var alignment = NSTextAlignment.left
        switch identifier.rawValue {
        case ColumnID.name:
            text = entry.baseName
            cell.iconView?.image = icon(for: entry)
            // Odznak „C“ za jménem šifrovaného archivu či položky; klik ukáže vysvětlení.
            cell.setEncryptionBadge(entry.isParent ? nil : panel.encryptionInfo(for: item))
        case ColumnID.ext:
            text = entry.ext
        case ColumnID.type:
            text = typeDescription(for: entry)
        case ColumnID.size:
            alignment = .right
            // Adresář ukazuje velikost spočítanou přes ⌥F10, jinak „DIR“.
            if entry.isParent {
                text = "UP-DIR"
            } else if item.isDir {
                text = panel.dirSize(of: item).map(formatExactSize) ?? "DIR"
            } else {
                text = formatExactSize(item.size)
            }
        case ColumnID.date:
            text = entry.isParent ? "" : formatDay(item.mtime)
        case ColumnID.time:
            text = entry.isParent ? "" : formatTime(item.mtime)
        case ColumnID.attr:
            text = entry.isParent ? "" : attributes(of: item)
        default:
            break
        }
        cell.textLabel.stringValue = text
        cell.textLabel.alignment = alignment
        cell.textLabel.textColor = color
        cell.textLabel.font = marked ? PanelFont.bold : PanelFont.regular
        cell.applyPanelFont()
        return cell
    }

    /// Klik do záhlaví mění řazení (opakovaný klik obrací pořadí).
    func tableView(_ tableView: NSTableView, didClick tableColumn: NSTableColumn) {
        switch tableColumn.identifier.rawValue {
        case ColumnID.name: panel.setSort(.name)
        case ColumnID.ext: panel.setSort(.ext)
        case ColumnID.size: panel.setSort(.size)
        case ColumnID.date, ColumnID.time: panel.setSort(.time)
        default: break
        }
        panel.delegate?.panelWantsActivation(panel)
    }

    /// Ikona položky: systémová ikona podle přípony (cache), „..“ šipka nahoru.
    func icon(for row: Row) -> NSImage? {
        row.isParent ? parentIcon : listIcon(for: row.item)
    }
}

/// Označí v editoru jméno bez přípony (jako Salamander při přejmenování).
/// - Parameters:
///   - name: jméno v editoru
///   - editor: editor textového pole
///   - wholeName: označit celé jméno (adresář)
func selectBaseName(of name: String, in editor: NSText, wholeName: Bool = false) {
    let base = wholeName ? name : splitExtension(name).base
    editor.selectedRange = NSRange(location: 0, length: (base as NSString).length)
}

/// Atributy ve stylu Salamandera (R = jen pro čtení, H = skrytý, L = odkaz,
/// E = šifrovaná položka archivu); sdílí panel i okno hledání.
func attributes(of item: Item) -> String {
    var text = ""
    if item.isReadonly { text += "R" }
    if item.isHidden { text += "H" }
    if item.isLink { text += "L" }
    if item.isEncrypted { text += "E" }
    return text
}

/// Přípony archivů, které MicroCommander otevře, ale macOS je bez aplikace
/// pro 7z/RAR nezná jako archiv (dostaly by obecnou ikonu dokumentu).
private let archiveExtensionsWithZipIcon: Set<String> = ["7z", "rar"]

/// Ikona položky seznamu: adresář / odkaz na adresář, soubor podle přípony (cache).
/// Archiv 7z/RAR, který systém nezná, dostane ikonu ZIPu.
func listIcon(for item: Item) -> NSImage {
    if item.isDir {
        return item.isLink ? folderLinkIcon : folderIcon
    }
    let ext = splitExtension(item.name).ext.lowercased()
    if let cached = iconCache[ext] {
        return cached
    }
    var type = ext.isEmpty ? UTType.data : (UTType(filenameExtension: ext) ?? .data)
    if archiveExtensionsWithZipIcon.contains(ext), !type.conforms(to: .archive) {
        type = .zip
    }
    let image = NSWorkspace.shared.icon(for: type)
    image.size = NSSize(width: 16, height: 16)
    iconCache[ext] = image
    return image
}

/// Sdílená písma seznamu souborů obou panelů všech oken a rozměry odvozené
/// z nich; vše se spočítá jednou při načtení a po změně nastavení (reload),
/// kreslení buněk jen čte uložené hodnoty.
enum PanelFont {
    /// Písma a rozměry pro jednu volbu písma.
    private struct Metrics {
        let regular: NSFont
        let bold: NSFont
        let lineHeight: CGFloat
        let rowHeight: CGFloat
        let baseline: CGFloat
        let textTop: CGFloat
        let iconSide: CGFloat
        let badgeSide: CGFloat

        /// - Parameter choice: volba písma panelu
        init(_ choice: FontChoice) {
            regular = choice.font
            // Tučná varianta; písmo bez tučného řezu zůstane běžné.
            bold = regular.boldVariant
            // Výška řádku a poloha účaří tak, jak text sází AppKit (kreslení
            // NSString i NSTextField) – u některých písem se liší od ascender − descender.
            let layout = NSLayoutManager()
            lineHeight = ceil(layout.defaultLineHeight(for: bold))
            let fragmentBaseline = layout.defaultBaselineOffset(for: bold)
            // Ikona položky roste poměrem velikosti písma k výchozím 12 pt
            // (nejméně 16 px), odznak šifrování s ní.
            iconSide = max(16, (16 * regular.pointSize / CGFloat(FontChoice.panelDefault.size)).rounded())
            badgeSide = (encryptionBadgeSize * iconSide / 16).rounded()
            // Řádek panelu je souměrný kolem středu verzálek (text tak vypadá
            // svisle na střed i u písem s neobvyklými metrikami) a vejde se do něj
            // ascender i descender; nejméně o bod vyšší než ikona (výchozí 17).
            let halfCap = bold.capHeight / 2
            let halfHeight = max(bold.ascender - halfCap, -bold.descender + halfCap)
            rowHeight = max(iconSide + 1, ceil(2 * halfHeight) + 2)
            baseline = (rowHeight / 2 + halfCap).rounded()
            textTop = baseline - fragmentBaseline
        }
    }

    /// Výška řádku textu výchozího písma (základ pro zvětšení buněk mřížky).
    private static let defaultLineHeight = Metrics(.panelDefault).lineHeight
    private static var metrics = Metrics(Settings.panelFont)

    /// Běžné písmo položek.
    static var regular: NSFont { metrics.regular }
    /// Tučné písmo označených položek.
    static var bold: NSFont { metrics.bold }
    /// Výška jednoho řádku textu písma při sazbě (bez okrajů).
    static var lineHeight: CGFloat { metrics.lineHeight }
    /// Výška řádku tabulky a Stručného režimu (nejméně o bod vyšší než ikona;
    /// při výchozím písmu původní výška 17).
    static var rowHeight: CGFloat { metrics.rowHeight }
    /// Strana ikony položky v tabulce a Stručném režimu (výchozí 16 px).
    static var iconSide: CGFloat { metrics.iconSide }
    /// Strana odznaku šifrování za jménem (výchozí encryptionBadgeSize).
    static var badgeSide: CGFloat { metrics.badgeSide }
    /// Účaří textu od horního okraje řádku panelu (text svisle na střed).
    static var baseline: CGFloat { metrics.baseline }
    /// Horní okraj sázeného řádku textu od horního okraje řádku panelu – při
    /// kreslení textu do obdélníku výšky `lineHeight` padne účaří na `baseline`.
    static var textTop: CGFloat { metrics.textTop }
    /// O kolik je řádek textu vyšší než u výchozího písma (nikdy záporné) –
    /// o tolik rostou buňky režimů Ikony, Miniatury a Dlaždice.
    static var extraLineHeight: CGFloat { max(0, lineHeight - defaultLineHeight) }
    /// Poměr šířky buněk Ikony/Miniatury/Dlaždice k výchozímu písmu (nejméně 1).
    static var widthScale: CGFloat { max(1, regular.pointSize / CGFloat(FontChoice.panelDefault.size)) }

    /// Znovu načte písma z nastavení (po změně Písma panelu).
    static func reload() {
        metrics = Metrics(Settings.panelFont)
    }
}

// Sdílené ikony seznamu.
private var iconCache: [String: NSImage] = [:]
private let folderIcon: NSImage = {
    let image = NSWorkspace.shared.icon(for: .folder)
    image.size = NSSize(width: 16, height: 16)
    return image
}()
private let folderLinkIcon: NSImage = {
    let image = NSWorkspace.shared.icon(for: .aliasFile)
    image.size = NSSize(width: 16, height: 16)
    return image
}()
private let parentIcon: NSImage? = {
    let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
    let image = NSImage(systemSymbolName: "arrow.turn.left.up", accessibilityDescription: "..")?
        .withSymbolConfiguration(config)
    return image
}()

/// Buňka tabulky: volitelná ikona + text, ve sloupci Jméno i odznak šifrování.
final class FileCellView: NSTableCellView {
    let textLabel = NSTextField(labelWithString: "")
    private(set) var iconView: NSImageView?
    /// Odznak „C“ hned za textem (jen sloupec Jméno, vytváří se až při potřebě).
    private var badgeView: EncryptionBadgeView?
    /// Vazby odznaku – aktivní jen při zobrazeném odznaku, jinak text sahá až k okraji.
    private var badgeConstraints: [NSLayoutConstraint] = []
    /// Poloha účaří textu od horního okraje buňky.
    private var baselineConstraint: NSLayoutConstraint!
    /// Rozměry ikony a odznaku (podle písma panelu).
    private var iconSizeConstraints: [NSLayoutConstraint] = []
    private var badgeSizeConstraints: [NSLayoutConstraint] = []

    /// Účaří textu, velikost ikony a odznaku podle písma panelu (po změně písma
    /// se znovu použité buňky přizpůsobí).
    func applyPanelFont() {
        baselineConstraint.constant = PanelFont.baseline
        iconSizeConstraints.forEach { $0.constant = PanelFont.iconSide }
        badgeSizeConstraints.forEach { $0.constant = PanelFont.badgeSide }
    }

    init(withIcon: Bool, identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        textLabel.lineBreakMode = .byTruncatingTail
        textLabel.font = PanelFont.regular
        textLabel.translatesAutoresizingMaskIntoConstraints = false
        textLabel.cell?.truncatesLastVisibleLine = true
        addSubview(textLabel)
        // Ve sloupci Jméno je text jen tak široký jako jméno (za ním může být
        // odznak), nejvýš po okraj buňky; ostatní sloupce vyplňuje celé
        // (zarovnání vpravo u velikosti).
        let textTrailing = withIcon
            ? textLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -2)
            : textLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2)
        // Účaří textu ve stejné výšce jako ve Stručném režimu (svisle na střed
        // podle písma panelu; nastavuje applyPanelFont).
        let baseline = textLabel.firstBaselineAnchor.constraint(equalTo: topAnchor, constant: PanelFont.baseline)
        baselineConstraint = baseline
        var constraints = [textTrailing, baseline]
        // Sloupec jména má ikonu vlevo od textu.
        if withIcon {
            let image = NSImageView()
            image.translatesAutoresizingMaskIntoConstraints = false
            // Ikona se zvětšuje i nad svou velikost 16 px (větší písmo panelu).
            image.imageScaling = .scaleProportionallyUpOrDown
            addSubview(image)
            iconView = image
            iconSizeConstraints = [image.widthAnchor.constraint(equalToConstant: PanelFont.iconSide),
                                   image.heightAnchor.constraint(equalToConstant: PanelFont.iconSide)]
            constraints += iconSizeConstraints + [
                image.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
                image.centerYAnchor.constraint(equalTo: centerYAnchor),
                textLabel.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 4),
            ]
        } else {
            constraints.append(textLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2))
        }
        NSLayoutConstraint.activate(constraints)
        textField = textLabel
    }

    required init?(coder: NSCoder) {
        fatalError(tr("Není podporováno"))
    }

    /// Zobrazí nebo skryje odznak šifrování za textem (klik na něj ukáže
    /// vysvětlení). Dlouhé jméno se zkrátí, odznak zůstává vždy vidět.
    /// - Parameter info: šifrování položky, nil = bez odznaku
    func setEncryptionBadge(_ info: EncryptionInfo?) {
        guard let info else {
            badgeView?.isHidden = true
            NSLayoutConstraint.deactivate(badgeConstraints)
            return
        }
        let badge = badgeView ?? makeBadgeView()
        badge.info = info
        badge.isHidden = false
        NSLayoutConstraint.activate(badgeConstraints)
    }

    /// Vytvoří odznak a jeho vazby (hned za textem, nejvýš po okraj buňky).
    private func makeBadgeView() -> EncryptionBadgeView {
        let badge = EncryptionBadgeView()
        badge.translatesAutoresizingMaskIntoConstraints = false
        badge.imageScaling = .scaleProportionallyUpOrDown
        badge.setAccessibilityRole(.button)
        addSubview(badge)
        badgeView = badge
        badgeSizeConstraints = [badge.widthAnchor.constraint(equalToConstant: PanelFont.badgeSide),
                                badge.heightAnchor.constraint(equalToConstant: PanelFont.badgeSide)]
        badgeConstraints = badgeSizeConstraints + [
            badge.leadingAnchor.constraint(equalTo: textLabel.trailingAnchor, constant: 3),
            badge.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -2),
            badge.centerYAnchor.constraint(equalTo: centerYAnchor),
        ]
        return badge
    }
}

/// Řádek tabulky: pozadí podle schématu (označené položky mohou mít vlastní)
/// a kurzor (výplň v aktivním panelu, tečkovaný rámeček v neaktivním).
final class SalRowView: NSTableRowView {
    var isCursor = false
    var isMarked = false
    var panelActive = false

    override func drawBackground(in dirtyRect: NSRect) {
        let colors = PanelColors.current
        colors.background(marked: isMarked).setFill()
        bounds.fill()
        guard isCursor else { return }
        colors.drawCursor(in: bounds.insetBy(dx: 1, dy: 0.5), active: panelActive, marked: isMarked)
    }

    override func drawSelection(in dirtyRect: NSRect) {
        // Výběr tabulky se nepoužívá – kurzor kreslí drawBackground.
    }
}

/// Tabulka panelu: veškeré klávesy a kliky řídí panel (žádný NSTableView výběr).
final class SalTableView: NSTableView {
    weak var owner: PanelView?
    /// Řádek, od kterého se počítá Shift+klik.
    private var anchorRow = 0

    override var acceptsFirstResponder: Bool { true }

    /// ⌘A (Označit › Označit vše, akce selectAll:) = příkaz Označit vše (rozhoduje hlavní okno).
    override func selectAll(_ sender: Any?) {
        owner?.performFromMenu(.selectAll)
    }

    // Úpravy › Kopírovat / Vyjmout / Vložit (akce copy:/cut:/paste: přes responder
    // chain) = schránka souborů panelu.
    @objc func copy(_ sender: Any?) {
        owner?.performFromMenu(.clipboardCopy)
    }

    @objc func cut(_ sender: Any?) {
        owner?.performFromMenu(.clipboardCut)
    }

    @objc func paste(_ sender: Any?) {
        owner?.performFromMenu(.clipboardPaste)
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { owner?.handleBecameFirstResponder() }
        return accepted
    }

    override func keyDown(with event: NSEvent) {
        guard let owner else { return super.keyDown(with: event) }
        owner.handleKeyDown(event, in: self)
    }

    override func doCommand(by selector: Selector) {
        if owner?.handleCommand(selector) != true {
            super.doCommand(by: selector)
        }
    }

    /// Rozpracované tažení (místo stisku myši).
    private var dragStart = PanelDragStart()

    override func mouseDown(with event: NSEvent) {
        guard let owner else { return }
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        let index = row >= 0 ? row : nil
        dragStart.begin(index: index, event: event)
        owner.handleClick(index: index, event: event, anchor: &anchorRow, in: self)
    }

    /// Tažení myší ze řádku položky = přetažení souborů do druhého panelu nebo jiné aplikace.
    override func mouseDragged(with event: NSEvent) {
        if let index = dragStart.indexToDrag(event) {
            owner?.beginFileDrag(index: index, event: event, in: self, undoMarkToggle: dragStart.toggledMark)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        return owner?.handleContextMenu(index: row >= 0 ? row : nil, in: self)
    }
}

/// Klávesy editačního pole přejmenování: Enter potvrdí, Escape zruší.
extension PanelView: NSTextFieldDelegate {
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === renameField else { return false }
        switch commandSelector {
        case #selector(NSResponder.insertNewline(_:)):
            finishInlineRename(commit: true)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            finishInlineRename(commit: false)
            return true
        default:
            return false
        }
    }

    /// Ztráta fokusu (klik jinam) přejmenování potvrdí, jako v Salamanderu.
    func controlTextDidEndEditing(_ notification: Notification) {
        guard notification.object as? NSTextField === renameField else { return }
        finishInlineRename(commit: true)
    }
}

/// Příjem souborů přetažených z jiné aplikace nebo z jiného panelu do adresáře panelu.
extension PanelView {
    /// Cíl puštění nad panelem: adresář panelu, nebo podadresář pod myší.
    private struct DropTarget {
        /// Cílový adresář uvnitř VFS panelu.
        let directory: String
        /// Cílový adresář na lokálním disku (nil v archivu a na FTP/SFTP).
        let localDirectory: String?
        /// Řádek podadresáře pod myší; nil = adresář panelu.
        let row: Int?
    }

    /// Operace a cíl pro tažení nad panelem podle zvyklostí macOS (stejně jako
    /// Finder): na stejném svazku přesun, s ⌥ kopie; na jiný svazek a na server
    /// kopie, s ⌘ přesun. Pustit lze do adresáře panelu, nebo na řádek
    /// podadresáře (i „..“) – pak se položky vloží do něj. Prázdná operace,
    /// když panel tažení nepřijme.
    private func dropOperation(for sender: NSDraggingInfo) -> (operation: NSDragOperation, target: DropTarget) {
        let target = dropRowTarget(for: sender)
            ?? DropTarget(directory: panel.location.path, localDirectory: panel.localDirectory, row: nil)
        // Do archivu zapisovat nelze. Do adresáře, ze kterého se táhne (tažení
        // z panelu MicroCommanderu, i z jiného okna), se tažení nepřijímá – do
        // jeho podadresáře ano.
        guard panel.location.vfs.writable else { return ([], target) }
        if target.row == nil, let source = sender.draggingSource as? PanelView,
           source.panel.location.isSame(as: panel.location) {
            return ([], target)
        }
        // Klávesy zúží nabídku zdroje už v systému: ⌥ nechá jen kopii, ⌘ jen
        // „generic“ (= přesun), ⌃ jen odkaz (ten panel nepřijímá). Systém se ale
        // řídí stavem kláves ze zpráv zdroje, které při stojící myši nemusí přijít
        // – panel proto nabídku zúží i sám podle právě držených kláves (dotaz
        // se opakuje i při stojící myši, viz periodické draggingUpdated).
        let mask = Self.narrowed(sender.draggingSourceOperationMask, by: dragModifiers())
        let copy: NSDragOperation? = mask.contains(.copy) ? .copy : nil
        let move: NSDragOperation? = mask.contains(.move) ? .move : mask.contains(.generic) ? .generic : nil
        // Přislíbené soubory zapisuje zdrojová aplikace sama – jen kopie a jen na lokální disk.
        guard !dragContent.paths.isEmpty else {
            return (dragContent.hasPromises && target.localDirectory != nil ? copy ?? [] : [], target)
        }
        // Na stejném svazku má přednost přesun, jinak kopie; nedovolí-li ji zdroj, ta druhá.
        let sameVolume = target.localDirectory.map { dragContent.isOnSourceVolume($0) } ?? false
        return ((sameVolume ? move ?? copy : copy ?? move) ?? [], target)
    }

    /// Cíl na řádku podadresáře pod myší; nil = pustí se do adresáře panelu
    /// (prázdné místo, soubor, tažený adresář sám).
    /// - Parameter sender: probíhající tažení
    private func dropRowTarget(for sender: NSDraggingInfo) -> DropTarget? {
        let view = focusView
        let point = view.convert(sender.draggingLocation, from: nil)
        // Jen viditelná část výpisu (pod řádkem adresáře či informačním řádkem
        // může ležet zarolovaný řádek, na který se pustit nemá).
        guard view.visibleRect.contains(point) else { return nil }
        let index: Int?
        if viewMode.usesTable {
            let row = tableView.row(at: point)
            index = row >= 0 ? row : nil
        } else {
            index = gridView.index(at: point)
        }
        guard let index, index < panel.rows.count else { return nil }
        let row = panel.rows[index]
        // „..“ v kořeni vede ven z VFS (archiv, server) – tam se nepouští.
        guard row.isParent ? panel.location.path != "/" : row.item.isDir else { return nil }
        let directory = row.isParent ? parentPath(panel.location.path) : joinPath(panel.location.path, row.item.name)
        let localDirectory = panel.location.vfs.realPath(directory)
        // Adresář nelze vložit sám do sebe ani do svého podadresáře.
        if let localDirectory, dragContent.isInsideDragged(localDirectory) { return nil }
        return DropTarget(directory: directory, localDirectory: localDirectory, row: index)
    }

    /// Ukáže rámeček kolem řádku podadresáře, do kterého se pustí, nebo ho skryje.
    /// - Parameter row: řádek cíle; nil = rámeček skrýt
    private func showDropHighlight(row: Int?) {
        guard let row else {
            dropHighlight.removeFromSuperview()
            return
        }
        let view = focusView
        let frame = (viewMode.usesTable ? tableView.rect(ofRow: row) : gridView.rect(for: row)).insetBy(dx: 1, dy: 0.5)
        // Při stojící myši (periodické draggingUpdated) se nic nemění.
        guard dropHighlight.superview !== view || dropHighlight.frame != frame else { return }
        view.addSubview(dropHighlight)
        dropHighlight.frame = frame
    }

    /// Zúží operace nabízené zdrojem tažení podle držených kláves se stejným
    /// významem kláves jako v systému: ⌥ kopie, ⌘ „generic“ (přesun), ⌃ nebo
    /// ⌥⌘ odkaz.
    /// - Parameters:
    ///   - offered: operace nabízené zdrojem
    ///   - modifiers: držené klávesy
    /// - Returns: zúžená nabídka. Na rozdíl od systému (ten by nabídku vynuloval)
    ///   zůstane nezměněná, když zdroj zvolenou operaci nenabízí – panel tak
    ///   neodmítne tažení ze zdroje, který klávesy ignoruje
    static func narrowed(_ offered: NSDragOperation, by modifiers: NSEvent.ModifierFlags) -> NSDragOperation {
        let wanted: NSDragOperation
        if modifiers.contains(.control) || modifiers.isSuperset(of: [.option, .command]) {
            wanted = .link
        } else if modifiers.contains(.option) {
            wanted = .copy
        } else if modifiers.contains(.command) {
            wanted = .generic
        } else {
            return offered
        }
        let narrowed = offered.intersection(wanted)
        return narrowed.isEmpty ? offered : narrowed
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        dragContent = DragContent(pasteboard: sender.draggingPasteboard)
        return draggingUpdated(sender)
    }

    /// Pohyb tažení nad panelem: operace podle cíle pod myší a rámeček kolem
    /// řádku podadresáře, do kterého se pustí.
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let (operation, target) = dropOperation(for: sender)
        showDropHighlight(row: operation.isEmpty ? nil : target.row)
        return operation
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        showDropHighlight(row: nil)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        showDropHighlight(row: nil)
    }

    /// Puštění souborů nad panelem: soubory z disku převezme hlavní okno
    /// (kopírování / přesun s průběhem a dotazem na přepsání), přislíbené
    /// soubory zapíše zdrojová aplikace přímo do cílového adresáře. Cílem je
    /// adresář panelu, nebo podadresář, nad jehož řádkem se pustilo.
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let (operation, target) = dropOperation(for: sender)
        showDropHighlight(row: nil)
        guard !operation.isEmpty else { return false }
        let pasteboard = sender.draggingPasteboard
        let paths = dragContent.paths
        if !paths.isEmpty {
            let move = operation != .copy
            // Operaci spustit až po skončení tažení – dialog nebo průběh by
            // jinak držel zdrojovou aplikaci uprostřed přetahování.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.inputHandler?.panelView(self, dropFiles: paths, into: target.directory, move: move)
            }
            return true
        }
        guard let directory = target.localDirectory,
              let receivers = pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil)
                as? [NSFilePromiseReceiver], !receivers.isEmpty else { return false }
        let destination = URL(fileURLWithPath: directory, isDirectory: true)
        for receiver in receivers {
            // Blok se volá pro každý doručený soubor: kurzor se postaví na nový
            // soubor, chybu zdrojové aplikace ukáže hlášení. Panel se obnoví jednou
            // za celou dávku (chvíli po posledním souboru), ne po každém souboru.
            receiver.receivePromisedFiles(atDestination: destination, options: [:], operationQueue: .main) { [weak self] url, error in
                guard let self else { return }
                if let error {
                    PromptDialog.show(title: tr("Přetažení souboru"), message: error.localizedDescription, over: self.window)
                    return
                }
                // Kurzor na nový soubor jen při puštění do adresáře panelu.
                if target.row == nil { self.panel.focus(name: url.lastPathComponent) }
                self.scheduleReload(after: 0.3)
            }
        }
        return true
    }

    /// Naplánuje obnovení panelu za chvíli; další naplánování to předchozí
    /// nahradí (jedno obnovení za dávku souborů, po operaci, kterou dokončuje
    /// jiná aplikace).
    /// - Parameter delay: prodleva v sekundách
    private func scheduleReload(after delay: TimeInterval) {
        let reload = #selector(reloadDeferred)
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: reload, object: nil)
        perform(reload, with: nil, afterDelay: delay)
    }

    /// Odložené obnovení panelu (viz scheduleReload).
    @objc private func reloadDeferred() {
        panel.reload()
    }
}

/// Přetahování souborů z panelu: do druhého panelu (i v jiném okně) a ven
/// z aplikace (Finder, Zprávy, Mail…) podle zvyklostí macOS.
extension PanelView: NSDraggingSource {
    /// Operace nabízené cíli tažení. Nabízí se vše a rozhoduje cíl: Finder
    /// (i panel, viz dropOperation) na stejném svazku přesouvá a s ⌥ kopíruje,
    /// na jiný svazek kopíruje a s ⌘ přesouvá, s ⌃ vytvoří odkaz. „delete“ je
    /// pro Koš v Docku: smazání pak provede zdroj (viz endedAt).
    static let offeredDragOperations: NSDragOperation = [.copy, .link, .generic, .move, .delete]

    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        Self.offeredDragOperations
    }

    /// Začátek tažení: po dobu tažení se hlídají klávesy, aby se kurzor u cíle
    /// (zelené plus kopie) změnil hned po stisku, ne až po pohybu myší.
    func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
        dragModifierWatcher = DragModifierWatcher()
    }

    /// Konec tažení: po puštění na Koš (cíl hlásí „delete“ a smazání nechává na
    /// zdroji) se tažené soubory přesunou do koše; po přesunu se panel obnoví –
    /// až za chvíli, protože cíl přesun dokončuje po skončení tažení.
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        dragModifierWatcher = nil
        guard !operation.isDisjoint(with: [.generic, .move, .delete]) else { return }
        if operation.contains(.delete) {
            // Chyba (např. disk bez koše) se ohlásí jednou za celé tažení.
            var failure: Error?
            for path in FileClipboard.paths(from: session.draggingPasteboard) {
                do {
                    try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
                } catch {
                    failure = error
                }
            }
            if let failure {
                PromptDialog.show(title: tr("Přesun do koše"), message: failure.localizedDescription, over: window)
            }
        }
        scheduleReload(after: 1)
    }
}

/// Hlídání kláves během tažení z panelu. Cíl tažení (Finder) se o stavu kláves
/// ⌥ / ⌘ / ⌃ dozvídá ze zpráv zdroje. Smyčka tažení si události bere z fronty
/// událostí aplikace a stav kláves čte z nich; v praxi se ale kurzor u cíle
/// (zelené plus kopie) po stisku klávesy při stojící myši nezměnil, až
/// s dalším pohybem (aplikace přitom události kláves sama nezachytává –
/// monitory událostí se během tažení nevolají). Hlídač proto při změně kláves
/// zařadí do téže fronty umělé nepatrné pohnutí myší s aktuálním stavem kláves:
/// o bod vedle a zpět, protože spolehlivě ověřený je jen účinek skutečného
/// pohybu (zda by stačila událost na stejném místě, ověřeno není).
/// Běží na vlastní frontě, aby nezávisel na režimu smyčky událostí při tažení,
/// a končí zánikem (konec tažení). Událost, která by dorazila až po konci
/// tažení, je neškodná – pohled panelu z ní nové tažení nezahájí.
final class DragModifierWatcher {
    /// Klávesy, které při tažení mění operaci.
    private static let watched: CGEventFlags = [.maskAlternate, .maskCommand, .maskControl]
    private let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInteractive))

    init() {
        var modifiers = Self.currentModifiers()
        timer.schedule(deadline: .now(), repeating: .milliseconds(50))
        // Blok nedrží hlídač samotný (jen stav kláves), aby hlídač mohl zaniknout.
        timer.setEventHandler {
            // Po puštění tlačítka už se nic neposílá (do zániku hlídače zbývá okamžik).
            guard CGEventSource.buttonState(.combinedSessionState, button: .left) else { return }
            let current = Self.currentModifiers()
            guard current != modifiers else { return }
            modifiers = current
            // postEvent lze podle dokumentace volat i mimo hlavní vlákno.
            for event in Self.nudgeEvents(flags: current) {
                NSApp.postEvent(event, atStart: false)
            }
        }
        timer.resume()
    }

    deinit {
        timer.cancel()
    }

    /// Aktuální stav sledovaných kláves.
    private static func currentModifiers() -> CGEventFlags {
        CGEventSource.flagsState(.combinedSessionState).intersection(watched)
    }

    /// Dvě události tažení levým tlačítkem na aktuální pozici myši – o bod vedle
    /// a zpět – nesoucí daný stav kláves.
    /// - Parameter flags: stav kláves zapsaný do událostí
    static func nudgeEvents(flags: CGEventFlags) -> [NSEvent] {
        guard let location = CGEvent(source: nil)?.location else { return [] }
        return [1, 0].compactMap { offset -> NSEvent? in
            let point = CGPoint(x: location.x + CGFloat(offset), y: location.y)
            guard let event = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDragged,
                                      mouseCursorPosition: point, mouseButton: .left) else { return nil }
            event.flags = flags
            return NSEvent(cgEvent: event)
        }
    }
}

/// Stav zahájení tažení myší společný pro tabulku i mřížku panelu: tažení
/// začne až po posunu o několik bodů, aby běžný klik/dvojklik fungoval dál.
struct PanelDragStart {
    /// Řádek pod stiskem myši; po zahájení tažení nil (jedno tažení na stisk).
    private var index: Int?
    private var location = NSPoint.zero
    /// Stisk byl ⌘klik, který přepnul označení položky (viz PanelView.handleClick);
    /// začne-li z něj tažení (⌘ = vynucený přesun), označení se vrátí.
    private(set) var toggledMark = false

    /// Stisk tlačítka myši nad položkou (nil = mimo položky).
    mutating func begin(index: Int?, event: NSEvent) {
        self.index = event.clickCount == 1 && !event.modifierFlags.contains(.shift) ? index : nil
        toggledMark = index != nil && event.modifierFlags.contains(.command)
        location = event.locationInWindow
    }

    /// Řádek k přetažení, jakmile se myš posune dost daleko (jen jednou za stisk).
    mutating func indexToDrag(_ event: NSEvent) -> Int? {
        guard let index else { return nil }
        let distance = hypot(event.locationInWindow.x - location.x, event.locationInWindow.y - location.y)
        guard distance >= 4 else { return nil }
        self.index = nil
        return index
    }
}

/// Řádek adresáře: tlačítko disku, cesta (klik = úprava), volné místo vpravo.
final class DirectoryLineView: NSView, NSTextFieldDelegate {
    let driveButton = NSButton()
    private let pathLabel = NSTextField(labelWithString: "")
    private let freeLabel = NSTextField(labelWithString: "")
    private let editField = NSTextField()

    var onDriveButton: ((NSButton) -> Void)?
    var onActivate: (() -> Void)?
    var onPathEntered: ((String) -> Void)?
    var onEditCancelled: (() -> Void)?

    /// Aktivní panel má zvýrazněný řádek adresáře (barva akcentu).
    var isActive = false {
        didSet { updateColors() }
    }

    /// Text cesty.
    var path: String = "" {
        didSet { pathLabel.stringValue = path }
    }

    /// Cesta nabízená k úpravě (cesta ve VFS panelu). Zobrazený text ji u
    /// archivu a serveru doplňuje o popisek, který do zadávané cesty nepatří.
    var editablePath: String = ""

    /// Text volného místa (prázdný = nezobrazovat).
    var freeSpace: String = "" {
        didSet { freeLabel.stringValue = freeSpace }
    }

    /// Bublinová nápověda k volnému místu (nil = žádná).
    var freeSpaceToolTip: String? {
        didSet { freeLabel.toolTip = freeSpaceToolTip }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false

        driveButton.image = NSImage(systemSymbolName: "internaldrive", accessibilityDescription: tr("Disk"))
        driveButton.imagePosition = .imageOnly
        driveButton.bezelStyle = .accessoryBarAction
        driveButton.isBordered = false
        driveButton.target = self
        driveButton.action = #selector(driveClicked(_:))
        driveButton.toolTip = tr("Změnit disk (⌥F1 / ⌥F2)")

        applyWindowFont()
        pathLabel.lineBreakMode = .byTruncatingHead
        freeLabel.alignment = .right

        editField.isHidden = true
        editField.delegate = self
        editField.focusRingType = .none
        editField.bezelStyle = .squareBezel

        for view in [driveButton, pathLabel, freeLabel, editField] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        pathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        freeLabel.setContentHuggingPriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            driveButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 3),
            driveButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            driveButtonWidth,
            pathLabel.leadingAnchor.constraint(equalTo: driveButton.trailingAnchor, constant: 3),
            pathLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            freeLabel.leadingAnchor.constraint(greaterThanOrEqualTo: pathLabel.trailingAnchor, constant: 8),
            freeLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            freeLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            editField.leadingAnchor.constraint(equalTo: driveButton.trailingAnchor, constant: 1),
            editField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            editField.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        updateColors()
    }

    required init?(coder: NSCoder) {
        fatalError(tr("Není podporováno"))
    }

    /// Barvy podle aktivity a schématu (titulek aktivního/neaktivního panelu).
    private func updateColors() {
        needsDisplay = true
        let colors = PanelColors.current
        let text = isActive ? colors.activeCaptionText : colors.inactiveCaptionText
        pathLabel.textColor = text
        freeLabel.textColor = text
        driveButton.contentTintColor = text
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    /// Pozadí kreslíme v draw(), aby dynamické systémové barvy sledovaly vzhled
    /// (CGColor ve vrstvě by se při přepnutí světlý/tmavý režim neaktualizovala).
    override func draw(_ dirtyRect: NSRect) {
        let colors = PanelColors.current
        let background = isActive ? colors.activeCaptionBackground : colors.inactiveCaptionBackground
        background.setFill()
        bounds.fill()
    }

    /// Klik na řádek: aktivuje panel; dvojklik začne úpravu cesty.
    override func mouseDown(with event: NSEvent) {
        onActivate?()
        if event.clickCount >= 2 {
            beginEditing()
        }
    }

    /// Pravé tlačítko na řádku adresáře: upravit cestu nebo ji kopírovat do
    /// schránky (jako kontextové menu cesty v Salamanderu).
    override func menu(for event: NSEvent) -> NSMenu? {
        onActivate?()
        let menu = NSMenu()
        let change = NSMenuItem(title: tr("Změnit adresář…"), action: #selector(changePathClicked(_:)), keyEquivalent: "")
        change.target = self
        menu.addItem(change)
        let copy = NSMenuItem(title: tr("Kopírovat cestu do schránky"), action: #selector(copyPathClicked(_:)), keyEquivalent: "")
        copy.target = self
        menu.addItem(copy)
        return menu
    }

    @objc private func copyPathClicked(_ sender: Any?) {
        copyTextToPasteboard(path)
    }

    @objc private func changePathClicked(_ sender: Any?) {
        beginEditing()
    }

    /// Zobrazí editační pole s cestou (Shift+F7 / ⌘G, dvojklik).
    func beginEditing() {
        editField.stringValue = editablePath
        editField.isHidden = false
        pathLabel.isHidden = true
        freeLabel.isHidden = true
        window?.makeFirstResponder(editField)
        editField.currentEditor()?.selectAll(nil)
    }

    /// Ukončí úpravu cesty a vrátí popisek.
    private func endEditing() {
        editField.isHidden = true
        pathLabel.isHidden = false
        freeLabel.isHidden = false
    }

    /// Enter potvrdí cestu, Escape úpravu zruší.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            let text = editField.stringValue
            endEditing()
            onPathEntered?(text)
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            endEditing()
            onEditCancelled?()
            return true
        }
        return false
    }

    /// Ztráta fokusu (klik jinam) úpravu zruší.
    func controlTextDidEndEditing(_ obj: Notification) {
        if !editField.isHidden {
            endEditing()
        }
    }

    @objc private func driveClicked(_ sender: NSButton) {
        onActivate?()
        onDriveButton?(sender)
    }

    /// Šířka tlačítka disku (původně 20) podle měřítka okna.
    private lazy var driveButtonWidth = driveButton.widthAnchor.constraint(equalToConstant: 20)

    /// Písma řádku podle písma okna (cesta tučně, volné místo menší) a ikona disku.
    func applyWindowFont() {
        driveButtonWidth.constant = WindowFont.scaled(20)
        driveButton.symbolConfiguration = WindowFont.symbolConfiguration
        pathLabel.font = WindowFont.bold(12)
        freeLabel.font = WindowFont.regular(11)
        editField.font = WindowFont.regular(12)
    }
}

/// Informační řádek pod panelem (položka pod kurzorem, souhrn označení).
final class InfoLineView: NSView {
    private let label = NSTextField(labelWithString: "")

    var text: String = "" {
        didSet { label.stringValue = text }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        applyWindowFont()
        label.lineBreakMode = .byTruncatingMiddle
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError(tr("Není podporováno"))
    }

    /// Písmo řádku podle písma okna.
    func applyWindowFont() {
        label.font = WindowFont.regular(11)
    }

    /// Horní dělicí čára (oddělení od tabulky).
    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
    }
}

/// Co nese tažení nad panelem: tažené soubory na disku, nebo přislíbené soubory
/// (Mail, Fotky, prohlížeč). Zjišťuje se jednou při vstupu tažení; dotazy při
/// každém pohybu myši (svazek, tažený adresář) pak nečtou disk opakovaně.
struct DragContent {
    /// Tažené soubory a adresáře na lokálním disku.
    let paths: [String]
    /// Nese tažení přislíbené soubory?
    let hasPromises: Bool
    /// Tažené cesty pro rychlé hledání předků cíle.
    private let pathSet: Set<String>
    /// Číslo zařízení (st_dev) prvního taženého souboru.
    private let sourceDevice: Int?
    /// Čísla zařízení již zjištěných cílových adresářů.
    private var targetDevices: [String: Int?] = [:]

    init(pasteboard: NSPasteboard? = nil) {
        paths = pasteboard.map { FileClipboard.paths(from: $0) } ?? []
        hasPromises = pasteboard?.canReadObject(forClasses: [NSFilePromiseReceiver.self], options: nil) ?? false
        pathSet = Set(paths)
        sourceDevice = paths.first.flatMap(Self.device)
    }

    /// Číslo zařízení (st_dev) položky; nil, když ho nelze zjistit.
    private static func device(_ path: String) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.systemNumber] as? Int
    }

    /// Leží tažené soubory na stejném svazku jako cílový adresář? Adresář může
    /// být symbolický odkaz na jiný svazek – rozhoduje jeho cíl.
    /// - Parameter directory: cílový adresář na lokálním disku
    mutating func isOnSourceVolume(_ directory: String) -> Bool {
        guard let sourceDevice else { return false }
        if targetDevices[directory] == nil {
            targetDevices[directory] = Self.device(URL(fileURLWithPath: directory).resolvingSymlinksInPath().path)
        }
        return targetDevices[directory] == sourceDevice
    }

    /// Je adresář některou z tažených položek nebo leží v ní? Prochází předky
    /// adresáře (ne všechny tažené cesty).
    /// - Parameter directory: cílový adresář na lokálním disku
    func isInsideDragged(_ directory: String) -> Bool {
        var current = directory
        while true {
            if pathSet.contains(current) { return true }
            let parent = parentPath(current)
            if parent == current { return false }
            current = parent
        }
    }
}

/// Rámeček kolem řádku podadresáře, do kterého se tažené položky pustí.
/// Leží nad tabulkou či mřížkou a myš nezachytává.
final class DropHighlightView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        fatalError(tr("Není podporováno"))
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override var wantsUpdateLayer: Bool { true }

    // Barva zvýraznění systému (i po přepnutí světlého/tmavého vzhledu).
    override func updateLayer() {
        layer?.borderColor = NSColor.controlAccentColor.cgColor
        layer?.borderWidth = 2
        layer?.cornerRadius = 4
        layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.15).cgColor
    }
}

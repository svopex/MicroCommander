// SPDX-FileCopyrightText: 2026 Open Samandarin Authors
// SPDX-License-Identifier: GPL-2.0-or-later

// Volba písma v Nastavení (Písmo panelu, Písmo okna) podle Salamandera:
// FontChoice (jméno a velikost), FontChoiceRow (tlačítko s nabídkou Výchozí
// písmo / Vlastní písmo… a náhled) a FontDialog podle dialogu Písmo, který
// otevírá Salamander: písmo, řez, velikost a ukázka vysázená zvoleným písmem ve
// skutečné velikosti. Systémový panel písem macOS velikost nenáhlédne (řezy
// ukazuje vždy malým písmem), proto vlastní dialog.

import AppKit

/// Volba písma: jméno písma (prázdné = systémové písmo) a velikost v bodech.
struct FontChoice: Equatable {
    /// Nejmenší a největší velikost, kterou jde zvolit (body).
    static let sizeRange: ClosedRange<Double> = 8...72
    /// Rozsah velikosti písma okna (větší by lišty roztáhly přes celé okno).
    static let windowSizeRange: ClosedRange<Double> = 8...32
    /// Výchozí písmo panelu (původní pevné písmo seznamu souborů).
    static let panelDefault = FontChoice(name: "", size: 12)
    /// Výchozí písmo okna (původní písmo lišt a informačního řádku).
    static let windowDefault = FontChoice(name: "", size: 11)

    /// PostScriptové jméno písma; prázdné = systémové písmo.
    private(set) var name: String
    /// Velikost v bodech, zaokrouhlená na celé body v povoleném rozsahu.
    private(set) var size: Double

    /// - Parameters:
    ///   - name: jméno písma (prázdné nebo systémové „.AppleSystemUI…“ = systémové písmo)
    ///   - size: velikost v bodech (zaokrouhlí se a omezí na `range`)
    ///   - range: povolený rozsah velikosti
    init(name: String, size: Double, range: ClosedRange<Double> = FontChoice.sizeRange) {
        // Systémové písmo má interní jméno s tečkou (např. v ručně upraveném
        // souboru nastavení) – ukládá se jako výchozí.
        self.name = name.hasPrefix(".") ? "" : name
        self.size = Self.clampedSize(size, to: range)
    }

    /// Velikost zaokrouhlená na celé body a omezená na rozsah.
    /// - Parameters:
    ///   - size: požadovaná velikost v bodech
    ///   - range: povolený rozsah
    static func clampedSize(_ size: Double, to range: ClosedRange<Double> = sizeRange) -> Double {
        min(max(size.rounded(), range.lowerBound), range.upperBound)
    }

    /// Písmo podle volby.
    var font: NSFont { font(ofSize: CGFloat(size)) }

    /// Písmo zvolené rodiny a řezu v jiné velikosti; neznámé (odinstalované)
    /// písmo nahradí systémové.
    /// - Parameter pointSize: velikost v bodech
    func font(ofSize pointSize: CGFloat) -> NSFont {
        if !name.isEmpty, let font = NSFont(name: name, size: pointSize) {
            return font
        }
        return NSFont.systemFont(ofSize: pointSize)
    }
}

/// Řádek volby písma v Nastavení jako v Salamanderu: tlačítko s nabídkou
/// Výchozí písmo / Vlastní písmo… (FontDialog) a náhled „12 pt. Jméno (výchozí
/// písmo)“ vysázený zvoleným písmem ve skutečné velikosti.
final class FontChoiceRow: NSStackView {
    /// Zvolené písmo (zápis jen překreslí náhled, změnu nehlásí).
    var choice: FontChoice {
        didSet { updatePreview() }
    }
    /// Uživatel písmo změnil (nabídkou nebo v dialogu) – Nastavení ho hned použije.
    var onUserChange: (() -> Void)?

    private let defaultChoice: FontChoice
    private let sizeRange: ClosedRange<Double>
    private let button = NSButton(title: "", target: nil, action: nil)
    private let preview = NSTextField(labelWithString: "")

    /// - Parameters:
    ///   - title: titulek tlačítka i dialogu (Písmo panelu, Písmo okna)
    ///   - defaultChoice: písmo položky Výchozí písmo
    ///   - sizeRange: povolený rozsah velikosti v dialogu
    init(title: String, defaultChoice: FontChoice, sizeRange: ClosedRange<Double>) {
        self.defaultChoice = defaultChoice
        self.sizeRange = sizeRange
        choice = defaultChoice
        super.init(frame: .zero)
        button.title = title
        button.target = self
        button.action = #selector(buttonClicked(_:))
        preview.lineBreakMode = .byTruncatingTail
        orientation = .horizontal
        spacing = 8
        addArrangedSubview(button)
        addArrangedSubview(preview)
        updatePreview()
    }

    required init?(coder: NSCoder) {
        fatalError(tr("Není podporováno"))
    }

    /// Náhled: velikost, jméno písma a druh (výchozí / vlastní), zvoleným písmem.
    private func updatePreview() {
        let font = choice.font
        let name = choice.name.isEmpty ? tr("Systémové písmo") : (font.displayName ?? font.fontName)
        let kind = choice == defaultChoice ? tr("výchozí písmo") : tr("vlastní písmo")
        preview.stringValue = "\(Int(choice.size)) pt. \(name) (\(kind))"
        preview.font = font
    }

    /// Tlačítko: nabídka Výchozí písmo / Vlastní písmo… pod tlačítkem (jako
    /// v Salamanderu), zaškrtnutá je platná volba.
    @objc private func buttonClicked(_ sender: NSButton) {
        let menu = NSMenu()
        let defaultItem = menu.addItem(withTitle: tr("Výchozí písmo"), action: #selector(defaultChosen(_:)), keyEquivalent: "")
        let customItem = menu.addItem(withTitle: tr("Vlastní písmo…"), action: #selector(customChosen(_:)), keyEquivalent: "")
        for item in [defaultItem, customItem] { item.target = self }
        defaultItem.state = choice == defaultChoice ? .on : .off
        customItem.state = choice == defaultChoice ? .off : .on
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 2), in: sender)
    }

    /// Výchozí písmo (hned se použije).
    @objc private func defaultChosen(_ sender: Any?) {
        choice = defaultChoice
        onUserChange?()
    }

    /// Vlastní písmo: dialog s ukázkou; každá změna v něm se hned použije,
    /// Zrušit v něm vrátí předchozí písmo.
    @objc private func customChosen(_ sender: Any?) {
        guard let window else { return }
        let previous = choice
        let dialog = FontDialog(title: button.title, choice: previous, sizeRange: sizeRange)
        dialog.onChange = { [weak self] choice in
            self?.choice = choice
            self?.onUserChange?()
        }
        dialog.begin(over: window) { [weak self] accepted in
            guard !accepted else { return }
            self?.choice = previous
            self?.onUserChange?()
        }
    }
}

/// Sheet pro výběr písma; změny hlásí `onChange`, zavření `begin(over:completion:)`.
final class FontDialog: NSWindowController, NSComboBoxDelegate {
    /// Obvyklé velikosti (do pole jde napsat i jinou v povoleném rozsahu).
    private static let commonSizes = [8, 9, 10, 11, 12, 13, 14, 16, 18, 20, 24, 28, 32, 36, 48, 64, 72]
    /// Index první rodiny v nabídce Písmo (před ní Systémové písmo a oddělovač).
    private static let firstFamilyItem = 2

    private let familyPopup = KeyLoopPopUpButton()
    private let facePopup = KeyLoopPopUpButton()
    private let sizeBox = NSComboBox()
    private let sample = NSTextField(labelWithString: tr("AaBbČčŘřŽž 0123 soubor.txt"))

    /// Rodiny písem v nabídce Písmo (od položky `firstFamilyItem`).
    private let families = NSFontManager.shared.availableFontFamilies
    /// PostScriptová jména řezů zvolené rodiny (pořadí jako v nabídce Řez).
    private var facePostScriptNames: [String] = []
    /// Povolený rozsah velikosti.
    private let sizeRange: ClosedRange<Double>
    /// Zvolená velikost v bodech (v rozsahu `sizeRange`).
    private var size: Double
    /// Volá se při změně písma v dialogu (Nastavení ho hned použije v panelech);
    /// psaní do pole velikosti mění jen ukázku, ohlásí se až po opuštění pole.
    var onChange: ((FontChoice) -> Void)?
    /// Naposledy ohlášená volba (stejná se znovu nehlásí).
    private var reportedChoice: FontChoice?

    /// Volba podle stavu dialogu: systémové písmo, nebo zvolený řez rodiny.
    var choice: FontChoice {
        let index = facePopup.indexOfSelectedItem
        // Systémové písmo nemá řezy v seznamu – jméno zůstane prázdné.
        let name = facePostScriptNames.indices.contains(index) ? facePostScriptNames[index] : ""
        return FontChoice(name: name, size: size, range: sizeRange)
    }

    /// - Parameters:
    ///   - title: titulek dialogu
    ///   - choice: písmo, které dialog ukáže po otevření
    ///   - sizeRange: povolený rozsah velikosti
    init(title: String, choice: FontChoice, sizeRange: ClosedRange<Double> = FontChoice.sizeRange) {
        self.sizeRange = sizeRange
        size = choice.size
        let window = DialogWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 300),
                                  styleMask: [.titled], backing: .buffered, defer: false)
        window.title = title
        super.init(window: window)
        window.onCancel = { [weak self] in self?.end(.cancel) }
        buildContent()
        select(choice)
    }

    required init?(coder: NSCoder) {
        fatalError(tr("Není podporováno"))
    }

    /// Zobrazí dialog jako sheet nad oknem; po zavření řekne, zda skončil OK
    /// (zvolené písmo už předal `onChange`). Dialog drží sám sebe až do zavření
    /// (closure sheetu).
    /// - Parameters:
    ///   - parent: okno, nad kterým se sheet zobrazí
    ///   - completion: true = OK, false = Zrušit / Escape
    func begin(over parent: NSWindow, completion: @escaping (Bool) -> Void) {
        guard let window else { return }
        parent.beginSheet(window) { response in
            withExtendedLifetime(self) { completion(response == .OK) }
        }
    }

    // MARK: Obsah

    /// Mřížka popisek a ovládacích prvků, rámeček s ukázkou a tlačítka OK / Zrušit.
    private func buildContent() {
        // Nabídka písma: systémové písmo, oddělovač, rodiny v lokalizovaných názvech.
        familyPopup.addItem(withTitle: tr("Systémové písmo"))
        familyPopup.menu?.addItem(.separator())
        for family in families {
            familyPopup.addItem(withTitle: NSFontManager.shared.localizedName(forFamily: family, face: nil))
        }
        familyPopup.target = self
        familyPopup.action = #selector(familyChanged(_:))
        facePopup.target = self
        facePopup.action = #selector(faceChanged(_:))

        // Velikost: nabídka obvyklých hodnot, do pole jde napsat i jiná.
        // Nabídka jen s velikostmi v povoleném rozsahu.
        let sizes = Self.commonSizes.filter { sizeRange.contains(Double($0)) }
        sizeBox.addItems(withObjectValues: sizes.map(String.init))
        sizeBox.numberOfVisibleItems = sizes.count
        sizeBox.delegate = self
        sizeBox.widthAnchor.constraint(equalToConstant: 80).isActive = true
        let sizeHint = NSTextField(labelWithString: "\(Int(sizeRange.lowerBound))–\(Int(sizeRange.upperBound)) pt")
        sizeHint.textColor = .secondaryLabelColor
        let sizeRow = NSStackView(views: [sizeBox, sizeHint])
        sizeRow.spacing = 8

        let grid = NSGridView(views: [
            [NSTextField(labelWithString: tr("Písmo:")), familyPopup],
            [NSTextField(labelWithString: tr("Řez:")), facePopup],
            [NSTextField(labelWithString: tr("Velikost:")), sizeRow],
        ])
        grid.rowSpacing = 10
        grid.columnSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline

        // Ukázka: rámeček pevné výšky (vejde se i 72 pt), text svisle na střed,
        // dlouhý se zkrátí.
        let sampleBox = NSBox()
        sampleBox.title = tr("Ukázka")
        sample.lineBreakMode = .byTruncatingTail
        sample.alignment = .center
        sample.translatesAutoresizingMaskIntoConstraints = false
        sampleBox.contentView?.addSubview(sample)

        let okButton = DialogButton(title: "OK", target: self, action: #selector(okClicked(_:)))
        okButton.keyEquivalent = "\r"
        let cancelButton = DialogButton(title: tr("Zrušit"), target: self, action: #selector(cancelClicked(_:)))
        cancelButton.keyEquivalent = "\u{1b}"

        let content = NSView()
        for view in [grid, sampleBox, okButton, cancelButton] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        let sampleContent = sampleBox.contentView!
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            grid.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            grid.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -20),
            familyPopup.widthAnchor.constraint(equalToConstant: 300),
            facePopup.widthAnchor.constraint(equalTo: familyPopup.widthAnchor),

            sampleBox.topAnchor.constraint(equalTo: grid.bottomAnchor, constant: 16),
            sampleBox.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            sampleBox.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            sampleBox.heightAnchor.constraint(equalToConstant: 120),
            sample.leadingAnchor.constraint(equalTo: sampleContent.leadingAnchor, constant: 8),
            sample.trailingAnchor.constraint(equalTo: sampleContent.trailingAnchor, constant: -8),
            sample.centerYAnchor.constraint(equalTo: sampleContent.centerYAnchor),

            cancelButton.topAnchor.constraint(equalTo: sampleBox.bottomAnchor, constant: 20),
            cancelButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            cancelButton.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
            cancelButton.widthAnchor.constraint(equalToConstant: 100),
            okButton.trailingAnchor.constraint(equalTo: cancelButton.leadingAnchor, constant: -10),
            okButton.centerYAnchor.constraint(equalTo: cancelButton.centerYAnchor),
            okButton.widthAnchor.constraint(equalToConstant: 100),
        ])
        window?.contentView = content
        window?.setContentSize(content.fittingSize)
        window?.initialFirstResponder = familyPopup
        window?.setKeyViewLoop([familyPopup, facePopup, sizeBox, okButton, cancelButton])
    }

    /// Nastaví ovládací prvky podle volby; písmo, které už není nainstalované,
    /// se ukáže jako systémové.
    /// - Parameter choice: písmo k zobrazení
    private func select(_ choice: FontChoice) {
        size = choice.size
        sizeBox.stringValue = String(Int(size))
        let font = choice.name.isEmpty ? nil : NSFont(name: choice.name, size: CGFloat(size))
        let familyIndex = font?.familyName.flatMap { families.firstIndex(of: $0) }
        familyPopup.selectItem(at: familyIndex.map { $0 + Self.firstFamilyItem } ?? 0)
        reloadFaces(preferring: font?.fontName)
        updateSample()
    }

    /// Naplní nabídku Řez řezy zvolené rodiny (u systémového písma jen Obyčejné)
    /// a vybere požadovaný řez, jinak první.
    /// - Parameter postScriptName: řez k výběru (PostScriptové jméno)
    private func reloadFaces(preferring postScriptName: String?) {
        facePopup.removeAllItems()
        facePostScriptNames = []
        let familyIndex = familyPopup.indexOfSelectedItem - Self.firstFamilyItem
        guard families.indices.contains(familyIndex) else {
            facePopup.addItem(withTitle: tr("Obyčejné"))
            facePopup.isEnabled = false
            return
        }
        // Členové rodiny: [PostScriptové jméno, název řezu, váha, rysy].
        let family = families[familyIndex]
        for member in NSFontManager.shared.availableMembers(ofFontFamily: family) ?? [] {
            guard let name = member.first as? String, let face = member.dropFirst().first as? String else { continue }
            facePostScriptNames.append(name)
            facePopup.addItem(withTitle: NSFontManager.shared.localizedName(forFamily: family, face: face))
        }
        facePopup.isEnabled = !facePostScriptNames.isEmpty
        facePopup.selectItem(at: postScriptName.flatMap { facePostScriptNames.firstIndex(of: $0) } ?? 0)
    }

    /// Ukázka zvoleným písmem ve skutečné velikosti; změnu volby ohlásí (onChange).
    /// - Parameter report: ohlásit změnu (při psaní do pole velikosti ne)
    private func updateSample(report: Bool = true) {
        let choice = choice
        sample.font = choice.font
        if report, choice != reportedChoice {
            reportedChoice = choice
            onChange?(choice)
        }
    }

    // MARK: Akce

    /// Jiná rodina: řez se stejným názvem jako dosud (např. Tučné), jinak první.
    @objc private func familyChanged(_ sender: Any?) {
        let previousFace = facePopup.titleOfSelectedItem
        reloadFaces(preferring: nil)
        if let previousFace, facePopup.itemTitles.contains(previousFace) {
            facePopup.selectItem(withTitle: previousFace)
        }
        updateSample()
    }

    @objc private func faceChanged(_ sender: Any?) {
        updateSample()
    }

    /// Výběr velikosti z nabídky pole.
    func comboBoxSelectionDidChange(_ notification: Notification) {
        guard let value = sizeBox.objectValueOfSelectedItem as? String else { return }
        applySize(value)
    }

    /// Psaní do pole velikosti: mění se jen ukázka (mezistavy jako „1“ při psaní
    /// „14“ nepřekreslují panely; neplatný text nic nemění).
    func controlTextDidChange(_ obj: Notification) {
        applySize(sizeBox.stringValue, report: false)
    }

    /// Opuštění pole velikosti: změna se ohlásí a text se srovná na skutečně
    /// použitou velikost.
    func controlTextDidEndEditing(_ obj: Notification) {
        applySize(sizeBox.stringValue)
        sizeBox.stringValue = String(Int(size))
    }

    /// Převede text na velikost (desetinná čárka i tečka; zaokrouhlí a omezí na rozsah).
    /// - Parameters:
    ///   - text: text z pole velikosti
    ///   - report: ohlásit změnu (onChange)
    private func applySize(_ text: String, report: Bool = true) {
        guard let value = Double(text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")),
              value > 0 else { return }
        size = FontChoice.clampedSize(value, to: sizeRange)
        updateSample(report: report)
    }

    @objc private func okClicked(_ sender: Any?) {
        // Rozepsaná velikost platí i bez opuštění pole.
        applySize(sizeBox.stringValue)
        end(.OK)
    }

    @objc private func cancelClicked(_ sender: Any?) {
        end(.cancel)
    }

    /// Zavře sheet s výsledkem (předá ho completion z `begin`).
    private func end(_ response: NSApplication.ModalResponse) {
        guard let window else { return }
        window.sheetParent?.endSheet(window, returnCode: response)
    }
}

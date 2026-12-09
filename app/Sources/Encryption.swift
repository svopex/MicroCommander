// SPDX-FileCopyrightText: 2026 Open Samandarin Authors
// SPDX-License-Identifier: GPL-2.0-or-later

// Odznak „C“ u šifrovaných ZIP archivů a jejich položek: model šifrování
// (ZipCrypto / AES), cache zjištěného šifrování souborů .zip na lokálním
// disku, obrázek odznaku a popover s vysvětlením po kliknutí.
// Červený odznak = slabá ochrana (ZipCrypto nebo jen část souborů šifrovaná),
// zelený = všechny neprázdné soubory šifrované AES, šedý přeškrtnutý = ZIP
// bez hesla, oranžový vykřičník = ZIP nejde přečíst (poškozený, neúplný…);
// poslední dva jen u souboru .zip, ne u položek uvnitř archivu.

import AppKit
import microcommander

/// Šifrování ZIP archivu (soubor .zip ve výpisu) nebo jedné položky uvnitř
/// otevřeného archivu – počty souborů podle metody šifrování.
struct EncryptionInfo: Equatable {
    /// Nešifrované neprázdné soubory (jen u celého archivu).
    var plain: UInt32 = 0
    var zipCrypto: UInt32 = 0
    var aes128: UInt32 = 0
    var aes192: UInt32 = 0
    var aes256: UInt32 = 0
    /// Nešifrované symbolické odkazy (jen u celého archivu; slabou ochranu nezakládají).
    var symlinks: UInt32 = 0
    /// Popisuje celý archiv, ne jednu položku uvnitř archivu.
    var isArchive = false
    /// Příklady nešifrovaných souborů archivu (prvních několik cest, limit určuje jádro).
    var plainExamples: [String] = []
    /// Popis problému archivu, který nejde přečíst (od jádra); nil = archiv je v pořádku.
    var problem: String?
    /// Druh archivu (SAL_VFS_*): u položek 7z a RAR se texty liší od ZIPu
    /// (jiné AES, slabá šifra starého RAR místo ZipCrypto, šifrovaná jména).
    var archiveKind: Int32 = SAL_VFS_ZIP

    /// Šifrování položky otevřeného archivu podle jejích příznaků.
    /// - Parameters:
    ///   - item: položka výpisu; nil, pokud není šifrovaná
    ///   - archiveKind: druh otevřeného archivu (SAL_VFS_*)
    init?(item: Item, archiveKind: Int32) {
        guard item.isEncrypted else { return nil }
        self.archiveKind = archiveKind
        // Kód metody z příznaků; neznámý kód se bere jako ZipCrypto (slabší varianta).
        switch item.encryptionMethod {
        case SAL_ENC_AES256: aes256 = 1
        case SAL_ENC_AES192: aes192 = 1
        case SAL_ENC_AES128: aes128 = 1
        default: zipCrypto = 1
        }
    }

    /// Šifrování celého archivu podle souhrnu z jádra (i archivu bez hesla).
    /// - Parameters:
    ///   - summary: výsledek sal_zip_probe_encryption
    ///   - plainExamples: příklady nešifrovaných souborů
    init(archive summary: SalZipEncryption, plainExamples: [String]) {
        plain = summary.plain
        zipCrypto = summary.zipcrypto
        aes128 = summary.aes128
        aes192 = summary.aes192
        aes256 = summary.aes256
        symlinks = summary.symlinks
        isArchive = true
        // Příklady se ukazují jen u částečně šifrovaného archivu; u archivu bez
        // hesla by jen zabíraly místo v cache.
        self.plainExamples = encryptedCount > 0 ? plainExamples : []
    }

    /// Archiv, který nejde přečíst (poškozený, neúplný, nepodporovaný…).
    /// - Parameter problem: popis problému od jádra
    init(problem: String) {
        self.problem = problem
        isArchive = true
    }

    /// Úroveň ochrany archivu či položky – rozhoduje o barvě odznaku a textech.
    enum Protection: Equatable {
        /// Archiv nejde přečíst – šifrování neznámé (popis problému od jádra).
        case unreadable(String)
        /// Žádný soubor není šifrovaný (archiv bez hesla).
        case none
        /// Aspoň jeden soubor je šifrovaný slabým ZipCrypto.
        case zipCrypto
        /// Šifrováno AES, ale část souborů je nešifrovaná.
        case partial
        /// Všechny neprázdné soubory jsou šifrované AES.
        case aes
    }

    /// Počet šifrovaných souborů.
    var encryptedCount: UInt32 { zipCrypto + aes128 + aes192 + aes256 }

    /// Úroveň ochrany podle počtů (ZipCrypto má přednost před částečným šifrováním).
    var protection: Protection {
        if let problem { return .unreadable(problem) }
        if encryptedCount == 0 { return .none }
        if zipCrypto > 0 { return .zipCrypto }
        return plain > 0 ? .partial : .aes
    }

    /// Položka archivu RAR (slabá šifra je tu stará šifra RAR, ne ZipCrypto).
    private var isRar: Bool { archiveKind == SAL_VFS_RAR }

    /// Název použitého AES (jedna síla „AES-256“, víc sil „AES-128/256“). Volá se jen
    /// bez ZipCrypto – šifrované soubory jsou pak nutně AES.
    private var aesName: String {
        "AES-" + [(aes128, "128"), (aes192, "192"), (aes256, "256")].filter { $0.0 > 0 }.map(\.1).joined(separator: "/")
    }

    /// Nadpis vysvětlení (a začátek tooltipu).
    var title: String {
        switch protection {
        case .unreadable: return tr("Archiv nejde přečíst")
        case .none: return tr("Archiv není chráněný heslem")
        case .zipCrypto: return isRar ? tr("Slabé šifrování starého RAR") : tr("Slabé šifrování ZipCrypto")
        case .partial: return tr("Archiv je šifrovaný jen částečně")
        case .aes: return tr("Šifrováno %@", aesName)
        }
    }

    /// Krátký popis pro informační řádek pod panelem.
    var statusText: String {
        switch protection {
        case .unreadable: return tr("archiv nejde přečíst")
        case .none: return tr("nešifrováno (bez hesla)")
        case .zipCrypto, .partial, .aes: break
        }
        let weak = isRar ? tr("šifrováno – stará šifra RAR (slabé)") : tr("šifrováno – ZipCrypto (slabé)")
        var text = zipCrypto > 0 ? weak : tr("šifrováno – %@", aesName)
        // U částečně šifrovaného archivu i poměr šifrovaných souborů.
        if plain > 0 {
            text += tr(", jen %@ z %@ souborů", String(encryptedCount), String(encryptedCount + plain))
        }
        return text
    }

    /// Tooltip odznaku.
    var toolTip: String {
        tr("%@ – klikněte pro vysvětlení", title)
    }

    /// Odstavce vysvětlení v popoveru.
    var explanation: [String] {
        // Archiv, který nejde přečíst: popis problému a co s ním.
        if case .unreadable(let problem) = protection {
            return [problem, tr("MicroCommander ho neotevře (Enter nabídne rozbalení nástrojem macOS s výpisem v terminálu). Jiné programy ho možná rozbalí – výsledek ale zkontrolujte, soubory mohou chybět nebo být poškozené.")]
        }
        // Archiv bez hesla: jen upozornění, počet souborů a doporučení.
        if protection == .none {
            var paragraphs = [tr("Žádný soubor v archivu není šifrovaný – obsah přečte kdokoli, kdo archiv získá (např. z disku, zálohy nebo přílohy e-mailu).")]
            if plain > 0 {
                paragraphs.append(tr("Soubory v archivu: %@.", tr("%@× nešifrováno", String(plain))))
            }
            paragraphs.append(tr("Citlivá data zabalte se šifrováním AES-256 (⌥F5)."))
            return paragraphs
        }
        var paragraphs: [String] = []
        if zipCrypto > 0, isRar {
            paragraphs.append(tr("Šifra archivů RAR 1.5 a 2.0 je slabá a prolomitelná bez ohledu na sílu hesla; RAR 3 a novější používá AES."))
        } else if zipCrypto > 0 {
            paragraphs.append(tr("Tradiční šifrování ZIP (ZipCrypto) je prolomitelné: kdo zná asi 12 bajtů obsahu některého souboru (např. hlavičku známého formátu), dešifruje archiv bez hesla – bez ohledu na sílu hesla. Komprese útok jen mírně ztíží."))
        }
        if plain > 0 {
            paragraphs.append(tr("Část souborů v archivu není šifrovaná – přečte je kdokoli i bez hesla."))
            // Příklady nešifrovaných souborů jako odrážky, zbytek jen počtem.
            if !plainExamples.isEmpty {
                var lines = [tr("Nešifrované soubory, například:")] + plainExamples.map { "• " + $0 }
                let remaining = Int(plain) - plainExamples.count
                if remaining > 0 {
                    lines.append(tr("… a dalších %@", String(remaining)))
                }
                paragraphs.append(lines.joined(separator: "\n"))
            }
        }
        if zipCrypto == 0 {
            paragraphs.append(archiveKind == SAL_VFS_ZIP
                ? tr("%@ je silné šifrování (WinZip AES); bezpečnost závisí na síle hesla.", aesName)
                : tr("%@ je silné šifrování; bezpečnost závisí na síle hesla.", aesName))
        }
        // Nešifrované odkazy prozradí jen cíl, proto odznak nezčervená – jen se uvedou.
        if symlinks > 0 {
            paragraphs.append(tr("Symbolické odkazy (%@×) nejsou šifrované – prozradí ale jen cestu, kam odkaz vede, ne obsah souborů.", String(symlinks)))
        }
        // 7z a RAR umí šifrovat i hlavičky – pak bez hesla nejdou vidět ani jména.
        paragraphs.append(archiveKind != SAL_VFS_ZIP
            ? tr("Jména souborů, velikosti a data změn jsou bez hesla viditelná, pokud archiv nemá šifrovaná i jména souborů.")
            : tr("Jména souborů, velikosti a data změn zůstávají viditelná i bez hesla."))
        // Počty souborů podle metody mají smysl jen u celého archivu.
        if isArchive {
            let counts = [(zipCrypto, isRar ? "RAR 2.0" : "ZipCrypto"), (aes128, "AES-128"), (aes192, "AES-192"), (aes256, "AES-256")]
                .filter { $0.0 > 0 }
                .map { tr("%@× %@", String($0.0), $0.1) }
                + (plain > 0 ? [tr("%@× nešifrováno", String(plain))] : [])
            paragraphs.append(tr("Soubory v archivu: %@.", counts.joined(separator: ", ")))
        }
        // Slabá ochrana (ZipCrypto nebo částečné šifrování) – doporučení přebalit.
        if protection == .zipCrypto || protection == .partial {
            paragraphs.append(tr("Doporučení: archiv rozbalte a znovu zabalte se šifrováním AES-256 (⌥F5)."))
        }
        return paragraphs
    }

    /// Obrázek odznaku: bílé „C“ v červeném (slabá ochrana) či zeleném (AES)
    /// kruhu, u archivu bez hesla šedé přeškrtnuté.
    var badgeImage: NSImage {
        switch protection {
        case .unreadable: return unreadableBadgeImage
        case .none: return unencryptedBadgeImage
        case .zipCrypto, .partial: return weakBadgeImage
        case .aes: return strongBadgeImage
        }
    }
}

/// Velikost odznaku v panelu (bod).
let encryptionBadgeSize: CGFloat = 14

/// Vykreslí odznak ze SF Symbolu s paletou: znak bílý, podklad dané barvy.
/// - Parameters:
///   - color: barva podkladu (kruh, trojúhelník)
///   - description: popis pro čtečku obrazovky
///   - symbolName: SF Symbol (výchozí „C“ v kruhu)
///   - pointSize: velikost symbolu
private func makeBadgeImage(color: NSColor, description: String,
                            symbolName: String = "c.circle.fill", pointSize: CGFloat = 12) -> NSImage {
    let configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
        .applying(NSImage.SymbolConfiguration(paletteColors: [.white, color]))
    let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: description)?
        .withSymbolConfiguration(configuration) ?? NSImage()
    image.isTemplate = false
    return image
}

/// Odznak archivu bez hesla: šedé „C“ přeškrtnuté bílou čarou (jako zákaz „\“).
/// Kreslí se při každém vykreslení, takže je ostrý v každém rozlišení.
private func makeUnencryptedBadgeImage() -> NSImage {
    let symbol = makeBadgeImage(color: .systemGray, description: tr("Nešifrováno"))
    let image = NSImage(size: NSSize(width: encryptionBadgeSize, height: encryptionBadgeSize), flipped: false) { rect in
        symbol.draw(in: rect)
        // Úhlopříčka zleva shora doprava dolů uvnitř kruhu (odsazená od okraje).
        let inset = rect.width * 0.2
        let slash = NSBezierPath()
        slash.move(to: NSPoint(x: rect.minX + inset, y: rect.maxY - inset))
        slash.line(to: NSPoint(x: rect.maxX - inset, y: rect.minY + inset))
        slash.lineWidth = 1.6
        slash.lineCapStyle = .round
        NSColor.white.setStroke()
        slash.stroke()
        return true
    }
    image.accessibilityDescription = symbol.accessibilityDescription
    return image
}

private let weakBadgeImage = makeBadgeImage(color: .systemRed, description: tr("Šifrováno"))
private let strongBadgeImage = makeBadgeImage(color: .systemGreen, description: tr("Šifrováno"))
private let unencryptedBadgeImage = makeUnencryptedBadgeImage()

/// Odznak archivu, který nejde přečíst: bílý vykřičník v oranžovém trojúhelníku.
private let unreadableBadgeImage = makeBadgeImage(color: .systemOrange, description: tr("Archiv nejde přečíst"),
                                                  symbolName: "exclamationmark.triangle.fill", pointSize: 11)

/// Odznak v buňce tabulky: klik otevře vysvětlení a nepohne kurzorem panelu.
final class EncryptionBadgeView: NSImageView {
    /// Zobrazené šifrování (obrázek, tooltip a obsah vysvětlení).
    var info: EncryptionInfo? {
        didSet {
            guard let info, info != oldValue else { return }
            image = info.badgeImage
            toolTip = info.toolTip
            setAccessibilityLabel(info.title)
        }
    }

    override func mouseDown(with event: NSEvent) {
        if let info {
            EncryptionPopover.show(info, relativeTo: bounds, of: self)
        }
    }
}

/// Popover s vysvětlením šifrování.
enum EncryptionPopover {
    /// Zobrazí vysvětlení u odznaku; Escape nebo klik jinam ho zavře.
    /// - Parameters:
    ///   - info: šifrování položky nebo archivu
    ///   - rect: obdélník odznaku v souřadnicích `view`
    ///   - view: pohled, ke kterému se popover ukotví
    static func show(_ info: EncryptionInfo, relativeTo rect: NSRect, of view: NSView) {
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = EncryptionPopoverController(info: info)
        popover.show(relativeTo: rect, of: view, preferredEdge: .maxY)
    }
}

/// Obsah popoveru: odznak s nadpisem a odstavce vysvětlení.
private final class EncryptionPopoverController: NSViewController {
    private let info: EncryptionInfo
    /// Šířka textu vysvětlení (body).
    private static let textWidth: CGFloat = 340
    /// Okraj obsahu od hrany bubliny (body); bublina má velké zaoblení rohů.
    private static let horizontalInset: CGFloat = 20
    private static let verticalInset: CGFloat = 16

    init(info: EncryptionInfo) {
        self.info = info
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError(tr("Není podporováno"))
    }

    override func loadView() {
        // Nadpis: odznak a tučný text vedle sebe.
        let badge = NSImageView(image: info.badgeImage)
        let title = NSTextField(labelWithString: info.title)
        title.font = .boldSystemFont(ofSize: 13)
        let header = NSStackView(views: [badge, title])
        header.spacing = 6

        // Odstavce se zalamují na pevnou šířku.
        let paragraphs = info.explanation.map { text -> NSTextField in
            let label = NSTextField(wrappingLabelWithString: text)
            label.preferredMaxLayoutWidth = Self.textWidth
            label.widthAnchor.constraint(equalToConstant: Self.textWidth).isActive = true
            return label
        }
        let stack = NSStackView(views: [header] + paragraphs)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        // Okraje přes vazby v obalovém pohledu: edgeInsets kořenového NSStackView
        // popover při výpočtu velikosti nerespektoval a text sahal až k hraně.
        stack.translatesAutoresizingMaskIntoConstraints = false
        let container = NSView()
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: Self.horizontalInset),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -Self.horizontalInset),
            stack.topAnchor.constraint(equalTo: container.topAnchor, constant: Self.verticalInset),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -Self.verticalInset),
        ])
        view = container
    }
}

/// Je soubor podle přípony ZIP archiv, jehož šifrování se zjišťuje?
func isZipArchiveName(_ name: String) -> Bool {
    ["zip", "jar"].contains(splitExtension(name).ext.lowercased())
}

/// Cache šifrování souborů .zip na lokálním disku (sdílená oběma panely).
/// Záznam platí, dokud se nezmění velikost ani čas změny souboru; ukládají se
/// i archivy bez hesla a nečitelné archivy (s popisem problému), aby se při
/// obnovení výpisu nečetly znovu.
/// Používá se z vláken na pozadí, přístup chrání zámek.
final class ZipEncryptionCache {
    static let shared = ZipEncryptionCache()

    /// Záznam cache: identita souboru (velikost + čas) a výsledek.
    private struct Entry {
        let size: UInt64
        let mtime: Int64
        let info: EncryptionInfo
    }

    private var entries: [String: Entry] = [:]
    private let lock = NSLock()
    /// Nejvyšší počet záznamů; po dosažení se cache vyprázdní (jednoduché a stačí).
    private static let capacity = 5000

    /// Zjistí šifrování archivů v lokálním adresáři (volat na pozadí – čte soubory).
    /// Na síťovém svazku se nezjišťuje nic (čtení mnoha archivů by bylo pomalé).
    /// - Parameters:
    ///   - items: soubory .zip z výpisu
    ///   - directory: lokální cesta adresáře
    /// - Returns: šifrování podle jména (i archivů bez hesla a nečitelných archivů)
    func lookup(_ items: [Item], in directory: String) -> [String: EncryptionInfo] {
        let volumeIsLocal = (try? URL(fileURLWithPath: directory).resourceValues(forKeys: [.volumeIsLocalKey]))?
            .volumeIsLocal ?? false
        guard volumeIsLocal else { return [:] }
        var results: [String: EncryptionInfo] = [:]
        for item in items {
            results[item.name] = info(path: joinPath(directory, item.name), size: item.size, mtime: item.mtime)
        }
        return results
    }

    /// Šifrování jednoho archivu z cache, nebo zjištěné jádrem (a uložené).
    private func info(path: String, size: UInt64, mtime: Int64) -> EncryptionInfo {
        lock.lock()
        let cached = entries[path]
        lock.unlock()
        if let cached, cached.size == size, cached.mtime == mtime {
            return cached.info
        }
        // Archiv, který nejde přečíst, dostane odznak „!“ s popisem problému od jádra.
        let info: EncryptionInfo
        switch probeZipEncryption(path: path) {
        case .success(let probe): info = EncryptionInfo(archive: probe.summary, plainExamples: probe.plainExamples)
        case .failure(let error): info = EncryptionInfo(problem: error.localizedDescription)
        }
        lock.lock()
        defer { lock.unlock() }
        if entries.count >= Self.capacity { entries.removeAll() }
        entries[path] = Entry(size: size, mtime: mtime, info: info)
        return info
    }
}

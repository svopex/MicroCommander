// SPDX-FileCopyrightText: 2026 Open Samandarin Authors
// SPDX-License-Identifier: GPL-2.0-or-later

// Odznak „C“ u archivů (ZIP, 7z, RAR, TAR, TAR.GZ, GZ) a šifrovaných položek
// uvnitř nich: model šifrování (ZipCrypto / stará šifra RAR / AES, šifrovaná
// jména), cache zjištěného šifrování souborů archivů na lokálním disku,
// obrázek odznaku a popover s vysvětlením po kliknutí.
// Červený odznak = slabá ochrana (ZipCrypto, stará šifra RAR nebo jen část
// souborů šifrovaná), zelený = všechny neprázdné soubory šifrované AES,
// zelený se zámkem = celý archiv šifrovaný i se jmény souborů (7z, RAR),
// šedý přeškrtnutý = archiv bez hesla (TAR a gzip
// vždy), oranžový vykřičník = archiv nejde přečíst (poškozený, neúplný…);
// poslední dva jen u souboru archivu, ne u položek uvnitř archivu.

import AppKit
import microcommander

/// Šifrování archivu (soubor archivu ve výpisu) nebo jedné položky uvnitř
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
    /// Druh archivu (SAL_VFS_*; 0 = neznámý): u 7z, RAR, TAR a gzip se texty
    /// liší od ZIPu (jiné AES, slabá šifra starého RAR místo ZipCrypto,
    /// šifrovaná jména, formát bez šifrování).
    var archiveKind: Int32 = SAL_VFS_ZIP
    /// Šifrované hlavičky 7z/RAR (bez hesla nejsou vidět ani jména): kód metody
    /// SAL_ENC_*, 0 = jména jsou vidět. Počty souborů pak zůstávají nulové.
    var namesEncryption: UInt32 = 0

    /// Šifrování položky otevřeného archivu podle jejích příznaků.
    /// - Parameters:
    ///   - item: položka výpisu; nil, pokud není šifrovaná
    ///   - archiveKind: druh otevřeného archivu (SAL_VFS_*)
    init?(item: Item, archiveKind: Int32) {
        guard item.isEncrypted else { return nil }
        self.archiveKind = archiveKind
        count(method: item.encryptionMethod)
    }

    /// Započte jeden šifrovaný soubor podle kódu metody SAL_ENC_*; neznámý kód
    /// se bere jako ZipCrypto (slabší varianta).
    private mutating func count(method: UInt32) {
        switch method {
        case SAL_ENC_AES256: aes256 += 1
        case SAL_ENC_AES192: aes192 += 1
        case SAL_ENC_AES128: aes128 += 1
        default: zipCrypto += 1
        }
    }

    /// Šifrování celého archivu podle souhrnu z jádra (i archivu bez hesla).
    /// - Parameters:
    ///   - summary: výsledek sal_archive_probe_encryption
    ///   - plainExamples: příklady nešifrovaných souborů
    init(archive summary: SalArchiveEncryption, plainExamples: [String]) {
        archiveKind = Int32(summary.kind)
        namesEncryption = summary.names_encryption
        plain = summary.plain
        zipCrypto = summary.zipcrypto
        aes128 = summary.aes128
        aes192 = summary.aes192
        aes256 = summary.aes256
        symlinks = summary.symlinks
        isArchive = true
        // Šifrovaná jména: počty bez hesla nejsou známé – metoda hlaviček určí sílu AES.
        if namesEncryption != 0 {
            count(method: namesEncryption)
        }
        // Příklady se ukazují jen u částečně šifrovaného archivu; u archivu bez
        // hesla by jen zabíraly místo v cache.
        self.plainExamples = encryptedCount > 0 ? plainExamples : []
    }

    /// Archiv, který nejde přečíst (poškozený, neúplný, nepodporovaný…).
    /// - Parameters:
    ///   - problem: popis problému od jádra
    ///   - archiveKind: druh archivu od jádra (SAL_VFS_*)
    init(problem: String, archiveKind: Int32) {
        self.problem = problem
        self.archiveKind = archiveKind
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
        /// Celý archiv je šifrovaný AES včetně jmen souborů (7z, RAR).
        case aesWithNames
    }

    /// Počet šifrovaných souborů.
    var encryptedCount: UInt32 { zipCrypto + aes128 + aes192 + aes256 }

    /// Úroveň ochrany podle počtů (ZipCrypto má přednost před částečným šifrováním).
    var protection: Protection {
        if let problem { return .unreadable(problem) }
        // Šifrovaná jména: celý archiv je chráněný AES (počty bez hesla nejsou známé).
        if namesEncryption != 0 { return .aesWithNames }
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

    /// Archiv formátu, který šifrovat neumí (TAR, gzip)?
    private var formatWithoutEncryption: Bool { archiveKind == SAL_VFS_TAR || archiveKind == SAL_VFS_GZ }

    /// Nadpis vysvětlení (a začátek tooltipu).
    var title: String {
        switch protection {
        case .unreadable: return tr("Archiv nejde přečíst")
        case .none: return tr("Archiv není chráněný heslem")
        case .zipCrypto: return isRar ? tr("Slabé šifrování starého RAR") : tr("Slabé šifrování ZipCrypto")
        case .partial: return tr("Archiv je šifrovaný jen částečně")
        case .aes: return tr("Šifrováno %@", aesName)
        case .aesWithNames: return tr("Šifrováno %@ i se jmény souborů", aesName)
        }
    }

    /// Krátký popis pro informační řádek pod panelem.
    var statusText: String {
        switch protection {
        case .unreadable: return tr("archiv nejde přečíst")
        case .none: return tr("nešifrováno (bez hesla)")
        case .aesWithNames: return tr("šifrováno – %@ i jména souborů", aesName)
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
        switch protection {
        case .unreadable(let problem):
            // Rozbalení nástrojem macOS (ditto) se nabízí jen u ZIPu.
            var paragraphs = [problem, tr("MicroCommander ho neotevře. Jiné programy ho možná rozbalí – výsledek ale zkontrolujte, soubory mohou chybět nebo být poškozené.")]
            if archiveKind == SAL_VFS_ZIP {
                paragraphs.append(tr("Enter nabídne rozbalení nástrojem macOS s výpisem v terminálu."))
            }
            return paragraphs
        // Šifrovaná jména (7z, RAR): bez hesla není co počítat ani vypsat.
        case .aesWithNames:
            return [tr("Archiv je šifrovaný celý včetně jmen souborů – bez hesla není vidět ani seznam souborů, jejich velikosti či data změn."),
                    tr("%@ je silné šifrování; bezpečnost závisí na síle hesla.", aesName)]
        case .none, .zipCrypto, .partial, .aes:
            break
        }
        // Archiv bez hesla: jen upozornění, počet souborů a doporučení.
        if protection == .none {
            var paragraphs = [tr("Žádný soubor v archivu není šifrovaný – obsah přečte kdokoli, kdo archiv získá (např. z disku, zálohy nebo přílohy e-mailu).")]
            if plain > 0 {
                paragraphs.append(tr("Soubory v archivu: %@.", tr("%@× nešifrováno", String(plain))))
            }
            // TAR a gzip heslo neumí vůbec – doporučení jiného formátu.
            paragraphs.append(formatWithoutEncryption
                ? tr("Formát TAR ani gzip šifrování neumí – citlivá data zabalte do ZIP nebo 7z s AES-256 (⌥F5).")
                : tr("Citlivá data zabalte se šifrováním AES-256 (⌥F5)."))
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
    /// kruhu, bílý zámek v zeleném kruhu u archivu šifrovaného i se jmény
    /// souborů, u archivu bez hesla šedé přeškrtnuté.
    var badgeImage: NSImage {
        switch protection {
        case .unreadable: return unreadableBadgeImage
        case .none: return unencryptedBadgeImage
        case .zipCrypto, .partial: return weakBadgeImage
        case .aes: return strongBadgeImage
        case .aesWithNames: return fullyEncryptedBadgeImage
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
/// Archiv šifrovaný celý i se jmény souborů (7z, RAR): zelený jako AES, ale
/// se zámkem místo „C“ – na první pohled je vidět, že bez hesla není vidět nic.
private let fullyEncryptedBadgeImage = makeBadgeImage(color: .systemGreen, description: tr("Šifrováno i se jmény souborů"),
                                                      symbolName: "lock.circle.fill")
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

/// Přípony archivů, u kterých se ve výpisu zjišťuje šifrování (odznak „C“);
/// .gz zahrnuje i .tar.gz.
private let probedArchiveExtensions: Set<String> = ["zip", "jar", "7z", "rar", "tar", "tgz", "gz"]

/// Je soubor podle přípony archiv, jehož šifrování se zjišťuje? Další díly
/// vícedílného RARu (`.part2.rar` …) se vynechají: knihovna z kteréhokoli dílu
/// čte celou sadu, stačí tedy zjistit první díl.
func isProbedArchiveName(_ name: String) -> Bool {
    let (base, ext) = splitExtension(name)
    guard probedArchiveExtensions.contains(ext.lowercased()) else { return false }
    if ext.lowercased() == "rar", let part = base.lowercased().range(of: ".part", options: .backwards),
       let number = Int(base[part.upperBound...]) {
        return number <= 1
    }
    return true
}

/// Je soubor podle přípony ZIP (rozbalení nástrojem macOS při problému)?
func isZipFileName(_ name: String) -> Bool {
    ["zip", "jar"].contains(splitExtension(name).ext.lowercased())
}

/// Cache šifrování souborů archivů na lokálním disku (sdílená oběma panely).
/// Záznam platí, dokud se nezmění velikost ani čas změny souboru; ukládají se
/// i archivy bez hesla a nečitelné archivy (s popisem problému), aby se při
/// obnovení výpisu nečetly znovu.
/// Používá se z vláken na pozadí, přístup chrání zámek.
final class ArchiveEncryptionCache {
    static let shared = ArchiveEncryptionCache()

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
    ///   - items: soubory archivů z výpisu
    ///   - directory: lokální cesta adresáře
    ///   - state: zrušení (panel přešel jinam – zbylé archivy se nezjišťují)
    /// - Returns: šifrování podle jména (i archivů bez hesla a nečitelných archivů)
    func lookup(_ items: [Item], in directory: String, state: ProgressState) -> [String: EncryptionInfo] {
        let volumeIsLocal = (try? URL(fileURLWithPath: directory).resourceValues(forKeys: [.volumeIsLocalKey]))?
            .volumeIsLocal ?? false
        guard volumeIsLocal else { return [:] }
        var results: [String: EncryptionInfo] = [:]
        for item in items where !state.isCancelled {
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
        let probe = probeArchiveEncryption(path: path)
        switch probe.result {
        case .success(let result): info = EncryptionInfo(archive: result.summary, plainExamples: result.plainExamples)
        case .failure(let error): info = EncryptionInfo(problem: error.localizedDescription, archiveKind: probe.kind)
        }
        lock.lock()
        defer { lock.unlock() }
        if entries.count >= Self.capacity { entries.removeAll() }
        entries[path] = Entry(size: size, mtime: mtime, info: info)
        return info
    }
}

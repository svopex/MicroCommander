// SPDX-FileCopyrightText: 2026 Open Samandarin Authors
// SPDX-License-Identifier: GPL-2.0-or-later

// End-to-end smoke test FFI vrstvy: projde open_local → list → copy
// (local→local) → move → mkdir → rename → delete → find → pack ZIP, 7z a TAR a ověří výsledky.
// Spustí se přes `make smoke`; nevyžaduje GUI, ověřuje vazbu Swift↔Rust jádro.

import Foundation
import microcommander

func expect(_ condition: Bool, _ message: String) {
    if condition {
        print("OK   \(message)")
    } else {
        print("FAIL \(message)")
        exit(1)
    }
}

func run() throws {
    // Dočasné adresáře pro test.
    let base = NSTemporaryDirectory() + "sal-ffi-smoke-\(getpid())"
    let srcDir = base + "/src"
    let dstDir = base + "/dst"
    try FileManager.default.createDirectory(atPath: srcDir + "/pod", withIntermediateDirectories: true)
    try "obsah a".write(toFile: srcDir + "/a.txt", atomically: true, encoding: .utf8)
    try "obsah b".write(toFile: srcDir + "/pod/b.txt", atomically: true, encoding: .utf8)
    try FileManager.default.createDirectory(atPath: dstDir, withIntermediateDirectories: true)

    // Otevření dvou lokálních VFS.
    guard let src = Vfs.openLocal(root: srcDir), let dst = Vfs.openLocal(root: dstDir) else {
        print("FAIL otevření lokálních VFS")
        exit(1)
    }
    expect(src.kind == SAL_VFS_LOCAL, "src.kind == SAL_VFS_LOCAL")
    expect(src.writable, "src.writable")

    // Výpis zdrojového adresáře.
    let items = try src.list("/")
    expect(items.contains { $0.name == "a.txt" && $0.isDir == false }, "list obsahuje a.txt")
    expect(items.contains { $0.name == "pod" && $0.isDir }, "list obsahuje pod")

    // Kopírování a.txt i podadresáře (rekurzivně) přes FFI.
    let state = ProgressState()
    try coreCopy(src: src, srcDir: "/", names: ["a.txt", "pod"], dst: dst, dstDir: "/",
                 overwrite: .ask, state: state)
    expect(dst.exists("/a.txt"), "kopie a.txt existuje v cíli")
    expect(dst.exists("/pod/b.txt"), "kopie pod/b.txt existuje v cíli")

    // Obsah zkopírovaného souboru odpovídá.
    let copied = try String(contentsOfFile: dstDir + "/pod/b.txt", encoding: .utf8)
    expect(copied == "obsah b", "obsah kopie odpovídá")

    // Přesun v rámci jednoho VFS celého disku – tak ho volá aplikace (oba panely
    // sdílejí lokální VFS s kořenem „/“): soubor i adresář musí změnit místo.
    let disk = Vfs.openLocal(root: nil)!
    let moveDir = base + "/presun"
    try FileManager.default.createDirectory(atPath: moveDir, withIntermediateDirectories: true)
    try coreMove(src: disk, srcDir: dstDir, names: ["a.txt", "pod"], dst: disk, dstDir: moveDir,
                 overwrite: .ask, state: state)
    expect(!dst.exists("/a.txt") && !dst.exists("/pod"), "přesun odebral položky ze zdroje")
    expect(FileManager.default.fileExists(atPath: moveDir + "/pod/b.txt"), "přesun položky doručil do cíle")
    // Přesun do téhož adresáře jádro odmítne (dřív „Přepsat“ soubor smazalo).
    do {
        try coreMove(src: disk, srcDir: moveDir, names: ["a.txt"], dst: disk, dstDir: moveDir,
                     overwrite: .overwrite, state: state)
        expect(false, "přesun do téhož adresáře musí selhat")
    } catch {
        expect(FileManager.default.fileExists(atPath: moveDir + "/a.txt"), "přesun do téhož adresáře nic nesmazal")
    }
    // Zpět do cíle – další kroky testu počítají s kopií v dst.
    try coreMove(src: disk, srcDir: moveDir, names: ["a.txt", "pod"], dst: disk, dstDir: dstDir,
                 overwrite: .ask, state: state)
    expect(dst.exists("/a.txt") && dst.exists("/pod/b.txt"), "přesun zpět proběhl")

    // Kopie a přesun pod novým jménem (F5/F6 s cílem „adresář/nové-jméno“):
    // vznikne soubor, ne adresář.
    try coreTransfer(move: false, src: disk, srcDir: dstDir, names: ["a.txt"], dst: disk, dstDir: moveDir,
                     dstNames: ["kopie.txt"], overwrite: .ask, state: state)
    expect(!disk.isDir(moveDir + "/kopie.txt") && disk.exists(moveDir + "/kopie.txt"), "kopie pod novým jménem je soubor")
    try coreTransfer(move: true, src: disk, srcDir: moveDir, names: ["kopie.txt"], dst: disk, dstDir: moveDir,
                     dstNames: ["presunuto.txt"], overwrite: .ask, state: state)
    expect(!disk.exists(moveDir + "/kopie.txt") && disk.exists(moveDir + "/presunuto.txt"),
           "přesun pod novým jménem v témže adresáři položku přejmenoval")

    // Mkdir přes FFI.
    try dst.mkdir("/novy")
    expect(dst.isDir("/novy"), "mkdir vytvořil adresář")

    // Rename přes FFI.
    try dst.rename(dir: "/", oldName: "novy", newName: "prejmenovany")
    expect(dst.exists("/prejmenovany"), "rename přejmenoval adresář")
    // Přejmenování na jméno existující položky ji nesmí nahradit.
    do {
        try dst.rename(dir: "/", oldName: "prejmenovany", newName: "a.txt")
        expect(false, "rename na existující jméno musí selhat")
    } catch {
        expect((error as? CoreError)?.isExistsConflict == true && dst.isDir("/prejmenovany"),
               "rename existující položku nenahradil")
    }

    // Mazání přes FFI (rekurzivně).
    try coreDelete(vfs: dst, dir: "/", names: ["prejmenovany", "pod", "a.txt"], state: state)
    let afterDelete = try dst.list("/")
    expect(afterDelete.isEmpty, "po smazání je cíl prázdný")

    // Hledání podle masky přes FFI.
    let collector = FindCollector()
    let findState = ProgressState()
    try coreFind(vfs: src, root: "/", mask: "*.txt", includeDirs: false,
                 state: findState, collector: collector)
    let found = collector.snapshot()
    expect(found.count == 2, "hledání *.txt našlo 2 soubory, našlo \(found.count)")

    // Výběr podle masky přes FFI (stejné masky jako hledání, včetně vyloučení).
    let selected = try coreMaskSelect(mask: "*.txt;*.md|b*", names: ["a.txt", "b.txt", "c.md", "d.log"])
    expect(selected == [true, false, true, false], "výběr podle masky s vyloučením")
    expect((try? coreMaskSelect(mask: "a|b|c", names: ["a"])) == nil, "chybná maska je chyba")

    // Balení do ZIP přes FFI a otevření archivu jako VFS.
    let zipPath = base + "/archiv.zip"
    try corePackZip(src: src, srcDir: "/", names: ["a.txt", "pod"], dest: zipPath, state: state)
    expect(FileManager.default.fileExists(atPath: zipPath), "ZIP archiv vytvořen")
    expect(probeArchive(path: zipPath) == SAL_VFS_ZIP, "probe rozpoznal ZIP")
    expect((try? probeArchiveEncryption(path: zipPath).result.get())?.plainExamples == ["a.txt", "pod/b.txt"],
           "sal_archive_probe_encryption vrátí nešifrované soubory jako příklady")
    guard let zipVfs = Vfs.openZip(path: zipPath) else {
        print("FAIL otevření ZIP archivu")
        exit(1)
    }
    let zipItems = try zipVfs.list("/")
    expect(zipItems.contains { $0.name == "a.txt" }, "ZIP výpis obsahuje a.txt")
    expect(zipItems.contains { $0.name == "pod" && $0.isDir }, "adresář v ZIP je ve výpisu adresářem")

    // Hledání v archivech přes FFI: položka uvnitř ZIP nese cestu archivu
    // a cestu uvnitř něj; bez volby se archiv neotevře.
    func findInBase(archives: Bool, content: String? = nil) throws -> [FindResult] {
        let archiveCollector = FindCollector()
        let spec = FindSpec(mask: "b.txt", subdirs: true, archives: archives, content: content.map { Array($0.utf8) },
                            caseSensitive: false, wholeWords: false, regex: false, hex: false)
        try coreFindEx(vfs: disk, root: base, spec: spec, state: ProgressState(), collector: archiveCollector)
        return archiveCollector.snapshot()
    }
    let inZip: (FindResult) -> Bool = { $0.archive == zipPath && $0.path == "/pod/b.txt" }
    expect(try !findInBase(archives: false).contains { $0.archive != nil }, "bez volby se v archivech nehledá")
    expect(try findInBase(archives: true).contains(where: inZip), "hledání v archivech najde pod/b.txt v ZIP")
    expect(try findInBase(archives: true, content: "obsah b").contains(where: inZip),
           "hledání v obsahu najde text i uvnitř ZIP")
    expect(try !findInBase(archives: true, content: "tohle tam neni").contains(where: inZip),
           "hledání v obsahu uvnitř ZIP nehlásí soubor bez textu")
    // Hledání přímo ve VFS archivu (vytřídění nálezů): výsledky nesou zadaný archiv.
    let directCollector = FindCollector()
    try coreFindEx(vfs: zipVfs, root: "/pod", spec: FindSpec(mask: "*", subdirs: false, caseSensitive: false,
                                                             wholeWords: false, regex: false, hex: false),
                   state: ProgressState(), collector: directCollector, archive: zipPath)
    expect(directCollector.snapshot().contains(where: inZip), "hledání ve VFS archivu označí nálezy archivem")

    // Zaheslovaný ZIP (AES-256) přes FFI: bez hesla / chybné heslo / správné heslo.
    let aesPath = base + "/tajne.zip"
    try corePackZip(src: src, srcDir: "/", names: ["a.txt", "pod"], dest: aesPath,
                    encryption: .aes256("Tajne-heslo"), state: state)
    guard let aesVfs = Vfs.openZip(path: aesPath) else {
        print("FAIL otevření AES ZIP archivu")
        exit(1)
    }
    expect(aesVfs.hasEncrypted, "AES ZIP hlásí šifrované položky")
    let aesItems = try aesVfs.list("/pod")
    expect(aesItems.first?.isEncrypted == true, "položka pod/b.txt má příznak šifrování")
    expect(aesItems.first?.encryptionMethod == SAL_ENC_AES256, "položka pod/b.txt má příznak AES-256")
    // Šifrování souboru .zip bez otevření archivu (odznak v panelu): AES-256 i ZipCrypto.
    let aesSummary = (try? probeArchiveEncryption(path: aesPath).result.get())?.summary
    expect(aesSummary?.aes256 == 2 && aesSummary?.plain == 0 && aesSummary?.zipcrypto == 0,
           "sal_archive_probe_encryption hlásí 2 soubory AES-256")
    let zipCryptoPath = base + "/stare.zip"
    try corePackZip(src: src, srcDir: "/", names: ["a.txt", "pod"], dest: zipCryptoPath,
                    encryption: .zipCrypto("stare"), state: state)
    let zipCryptoSummary = (try? probeArchiveEncryption(path: zipCryptoPath).result.get())?.summary
    expect(zipCryptoSummary?.zipcrypto == 2 && zipCryptoSummary?.aes256 == 0,
           "sal_archive_probe_encryption hlásí 2 soubory ZipCrypto")
    let zipCryptoItems = try Vfs.openZip(path: zipCryptoPath)?.list("/pod") ?? []
    expect(zipCryptoItems.first?.encryptionMethod == SAL_ENC_ZIPCRYPTO, "položka ZipCrypto archivu má příznak ZipCrypto")
    // Soubor, který není ZIP: zjištění i otevření selžou se srozumitelným popisem.
    if case .failure(let probeError) = probeArchiveEncryption(path: srcDir + "/a.txt").result {
        expect(probeError.localizedDescription.contains("není ZIP"), "sal_archive_probe_encryption popíše soubor, který není ZIP")
    } else {
        expect(false, "sal_archive_probe_encryption odmítne soubor, který není ZIP")
    }
    do {
        _ = try Vfs.openZipChecked(path: srcDir + "/a.txt")
        expect(false, "sal_open_zip odmítne soubor, který není ZIP")
    } catch {
        expect(error.localizedDescription.contains("není ZIP"), "sal_open_zip vrátí popis problému")
    }
    let aesOut = base + "/aes-out"
    try FileManager.default.createDirectory(atPath: aesOut, withIntermediateDirectories: true)
    // Cíl přes VFS celého disku (aesOut je absolutní cesta).
    // Kopie ze šifrovaného archivu: postupně bez hesla, se špatným a se správným.
    func copyFromAes() -> CoreError? {
        do {
            try coreCopy(src: aesVfs, srcDir: "/pod", names: ["b.txt"], dst: disk, dstDir: aesOut,
                         overwrite: .overwrite, state: ProgressState())
            return nil
        } catch {
            return error as? CoreError
        }
    }
    expect(copyFromAes()?.isPasswordRequired == true, "kopie bez hesla → SAL_ERR_PASSWORD_REQUIRED")
    aesVfs.setPassword("spatne")
    expect(copyFromAes()?.isBadPassword == true, "chybné heslo → SAL_ERR_BAD_PASSWORD")
    aesVfs.setPassword("Tajne-heslo")
    let finalError = copyFromAes()
    expect(finalError == nil, "správné heslo → kopie proběhla \(finalError?.localizedDescription ?? "")")
    let decrypted = try? String(contentsOfFile: aesOut + "/b.txt", encoding: .utf8)
    expect(decrypted == "obsah b", "dešifrovaný obsah odpovídá")

    // Kompatibilita: archiv musí rozbalit i libarchive (bsdtar) – nezávislá implementace AES.
    if FileManager.default.isExecutableFile(atPath: "/usr/bin/bsdtar") {
        let external = base + "/bsdtar-out"
        try FileManager.default.createDirectory(atPath: external, withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/bsdtar")
        process.arguments = ["-xf", aesPath, "--passphrase", "Tajne-heslo", "-C", external]
        try process.run()
        process.waitUntilExit()
        let content = try? String(contentsOfFile: external + "/pod/b.txt", encoding: .utf8)
        expect(process.terminationStatus == 0 && content == "obsah b", "bsdtar (libarchive) rozbalil AES-256 archiv")

        // Opačný směr: archiv zašifrovaný libarchive (AES-256, AES-128 i ZipCrypto) čte naše jádro.
        let methods: [(String, String, KeyPath<SalArchiveEncryption, UInt32>)] =
            [("aes256", "AES-256", \.aes256), ("aes128", "AES-128", \.aes128), ("traditional", "ZipCrypto", \.zipcrypto)]
        for (method, label, count) in methods {
            let foreign = base + "/foreign-\(method).zip"
            let create = Process()
            create.executableURL = URL(fileURLWithPath: "/usr/bin/bsdtar")
            create.arguments = ["--format", "zip", "--options", "zip:encryption=\(method)",
                                "--passphrase", "Cizi-heslo", "-cf", foreign, "-C", srcDir, "a.txt"]
            try create.run()
            create.waitUntilExit()
            guard create.terminationStatus == 0, let foreignVfs = Vfs.openZip(path: foreign) else {
                expect(false, "bsdtar vytvořil \(label) archiv")
                continue
            }
            foreignVfs.setPassword("Cizi-heslo")
            let out = base + "/foreign-out-\(method)"
            try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
            try coreCopy(src: foreignVfs, srcDir: "/", names: ["a.txt"], dst: disk, dstDir: out,
                         overwrite: .overwrite, state: ProgressState())
            let text = try? String(contentsOfFile: out + "/a.txt", encoding: .utf8)
            expect(foreignVfs.hasEncrypted && text == "obsah a", "jádro přečetlo \(label) archiv z bsdtar")
            // Metodu šifrování cizího archivu jádro rozliší stejně jako u vlastního.
            expect((try? probeArchiveEncryption(path: foreign).result.get())?.summary[keyPath: count] == 1, "sal_archive_probe_encryption pozná \(label) archiv z bsdtar")
        }
    }

    // 7z přes FFI: balení se šifrováním obsahu i jmen, otevření s heslem, kopie ven.
    let sevenPath = base + "/tajne.7z"
    try corePack7z(src: src, srcDir: "/", names: ["a.txt", "pod"], dest: sevenPath,
                   password: "Tajne-heslo", encryptNames: true, state: state)
    expect(probeArchive(path: sevenPath) == SAL_VFS_7Z, "probe rozpoznal 7z")
    // Šifrovaná jména: bez hesla ani výpis, chybné heslo se pozná už při otevření.
    do {
        _ = try Vfs.openArchiveChecked(path: sevenPath)
        expect(false, "7z se šifrovanými jmény nejde otevřít bez hesla")
    } catch {
        expect((error as? CoreError)?.isPasswordRequired == true, "7z bez hesla → SAL_ERR_PASSWORD_REQUIRED")
    }
    do {
        _ = try Vfs.openArchiveChecked(path: sevenPath, password: "spatne")
        expect(false, "7z s chybným heslem nejde otevřít")
    } catch {
        expect((error as? CoreError)?.isBadPassword == true, "7z s chybným heslem → SAL_ERR_BAD_PASSWORD")
    }
    guard let sevenVfs = try Vfs.openArchiveChecked(path: sevenPath, password: "Tajne-heslo") else {
        print("FAIL otevření 7z archivu s heslem")
        exit(1)
    }
    expect(sevenVfs.kind == SAL_VFS_7Z && sevenVfs.isArchive && sevenVfs.password == "Tajne-heslo",
           "7z otevřený s heslem (heslo zná i UI)")
    expect((try sevenVfs.list("/pod")).first?.encryptionMethod == SAL_ENC_AES256, "položka 7z má příznak AES-256")
    let sevenOut = base + "/7z-out"
    try FileManager.default.createDirectory(atPath: sevenOut, withIntermediateDirectories: true)
    try coreCopy(src: sevenVfs, srcDir: "/", names: ["a.txt", "pod"], dst: disk, dstDir: sevenOut,
                 overwrite: .overwrite, state: ProgressState())
    let sevenText = try? String(contentsOfFile: sevenOut + "/pod/b.txt", encoding: .utf8)
    expect(sevenText == "obsah b", "obsah rozbaleného 7z odpovídá")
    // Odznak u souboru 7z se šifrovanými jmény: metoda hlaviček a druh archivu.
    let sevenProbe = (try? probeArchiveEncryption(path: sevenPath).result.get())?.summary
    expect(sevenProbe?.names_encryption == SAL_ENC_AES256 && sevenProbe?.kind == UInt32(SAL_VFS_7Z),
           "sal_archive_probe_encryption pozná 7z se šifrovanými jmény")
    // Nešifrovaný 7z musí přečíst i libarchive (bsdtar) – nezávislá implementace.
    let plainSeven = base + "/otevrene.7z"
    try corePack7z(src: src, srcDir: "/", names: ["a.txt", "pod"], dest: plainSeven,
                   password: nil, encryptNames: false, state: state)
    if FileManager.default.isExecutableFile(atPath: "/usr/bin/bsdtar") {
        let external = base + "/bsdtar-7z"
        try FileManager.default.createDirectory(atPath: external, withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/bsdtar")
        process.arguments = ["-xf", plainSeven, "-C", external]
        try process.run()
        process.waitUntilExit()
        let content = try? String(contentsOfFile: external + "/pod/b.txt", encoding: .utf8)
        expect(process.terminationStatus == 0 && content == "obsah b", "bsdtar (libarchive) rozbalil 7z z jádra")
    }

    // TAR a TAR.GZ přes FFI: balení jádrem, rozbalení nezávislým bsdtar
    // (TAR.GZ i přečtení zpět jádrem jako archiv).
    for (fileName, gzip) in [("balik.tar", false), ("balik.tar.gz", true)] {
        let tarPath = base + "/" + fileName
        try corePackTar(src: src, srcDir: "/", names: ["a.txt", "pod"], dest: tarPath, gzip: gzip, state: state)
        expect(probeArchive(path: tarPath) == SAL_VFS_TAR, "probe rozpoznal \(fileName)")
        let tarProbe = (try? probeArchiveEncryption(path: tarPath).result.get())?.summary
        expect(tarProbe?.kind == UInt32(SAL_VFS_TAR) && tarProbe?.aes256 == 0, "\(fileName) má odznak bez hesla")
        let external = base + "/bsdtar-" + fileName
        try FileManager.default.createDirectory(atPath: external, withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/bsdtar")
        process.arguments = ["-xf", tarPath, "-C", external]
        try process.run()
        process.waitUntilExit()
        let content = try? String(contentsOfFile: external + "/pod/b.txt", encoding: .utf8)
        expect(process.terminationStatus == 0 && content == "obsah b", "bsdtar rozbalil \(fileName) z jádra")
    }
    // Samostatný gzip (bez TAR): archiv s jedinou položkou bez přípony .gz.
    let gzPath = base + "/zprava.txt.gz"
    let gzip = Process()
    gzip.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
    gzip.arguments = ["-k", "-c", srcDir + "/a.txt"]
    FileManager.default.createFile(atPath: gzPath, contents: nil)
    gzip.standardOutput = FileHandle(forWritingAtPath: gzPath)
    try gzip.run()
    gzip.waitUntilExit()
    expect(probeArchive(path: gzPath) == SAL_VFS_GZ, "probe rozpoznal samostatný gzip")
    if let gzVfs = try Vfs.openArchiveChecked(path: gzPath) {
        let gzItems = try gzVfs.list("/")
        expect(gzItems.map(\.name) == ["a.txt"] && gzItems.first?.size == 7, "gzip má jedinou položku a.txt (jméno z hlavičky)")
        let gzOut = base + "/gz-out"
        try FileManager.default.createDirectory(atPath: gzOut, withIntermediateDirectories: true)
        try coreCopy(src: gzVfs, srcDir: "/", names: ["a.txt"], dst: disk, dstDir: gzOut, overwrite: .overwrite, state: ProgressState())
        expect((try? String(contentsOfFile: gzOut + "/a.txt", encoding: .utf8)) == "obsah a", "obsah rozbaleného gzip odpovídá")
    } else {
        expect(false, "samostatný gzip jde otevřít jako archiv")
    }

    // SFTP přes FFI proti dočasnému sshd (jen když ho spustil tests/sftp_test.sh).
    let environment = ProcessInfo.processInfo.environment
    if let portText = environment["SAL_TEST_SSH_PORT"], let port = UInt16(portText),
       let keys = environment["SAL_TEST_SSH_KEYDIR"] {
        let user = NSUserName()
        expect(sshKeyEncrypted(path: keys + "/id_pass") == true, "FFI: klíč s heslem rozpoznán jako šifrovaný")
        expect(sshKeyEncrypted(path: keys + "/id_plain") == false, "FFI: klíč bez hesla není šifrovaný")
        expect(sshKeyEncrypted(path: keys + "/neexistuje") == nil, "FFI: neexistující klíč = nil")
        do {
            let sftp = try Vfs.connectSftpKey(host: "127.0.0.1", port: port, user: user, keyPath: keys + "/id_pass",
                                              passphrase: "tajne-heslo", timeout: 10)
            expect(sftp.kind == SAL_VFS_SFTP, "FFI: SFTP klíčem s heslem připojeno")
            expect((try? sftp.list("/"))?.isEmpty == false, "FFI: výpis domovského adresáře přes SFTP")
        } catch {
            expect(false, "FFI: SFTP klíčem selhalo: \(error.localizedDescription)")
        }
        do {
            _ = try Vfs.connectSftpKey(host: "127.0.0.1", port: port, user: user, keyPath: keys + "/id_other",
                                       passphrase: "", timeout: 10)
            expect(false, "FFI: neautorizovaný klíč se nesmí přihlásit")
        } catch {
            expect(error.localizedDescription.contains("odmítl"), "FFI: neautorizovaný klíč → „server klíč odmítl“")
        }
        if environment["SAL_TEST_SSH_AGENT_SOCK"] != nil {
            setenv("SSH_AUTH_SOCK", environment["SAL_TEST_SSH_AGENT_SOCK"]!, 1)
            let agent = try? Vfs.connectSftpAgent(host: "127.0.0.1", port: port, user: user, timeout: 10)
            expect(agent != nil, "FFI: SFTP přes ssh-agent připojeno")
        }
    }

    // Uklid.
    try? FileManager.default.removeItem(atPath: base)
    print("SMOKE TEST OK")
}

do {
    try run()
} catch {
    print("FAIL výjimka: \(error)")
    exit(1)
}

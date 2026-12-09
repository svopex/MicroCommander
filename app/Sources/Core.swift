// SPDX-FileCopyrightText: 2026 Open Samandarin Authors
// SPDX-License-Identifier: GPL-2.0-or-later

// Swift obálka nad C ABI jádra salcore (core/include/microcommander.h).
// Poskytuje bezpečné Swift API: třída Vfs (handle + list), Item, operace
// s progresem a zrušením. Volání jádra bez zamykání – jeden handle lze
// používat z více vláken zároveň (jádro si sdílený stav zamyká samo).

import Foundation
import microcommander

// Konstanty z microcommander.h – C makra (#define) se do Swiftu neimportují,
// proto je deklarujeme přímo (hodnoty musí odpovídat hlavičce).
let SAL_OK: Int32 = 0
let SAL_ERR_CANCELLED: Int32 = 1
let SAL_ERR_GENERIC: Int32 = -1
let SAL_ERR_NOT_FOUND: Int32 = -2
let SAL_ERR_EXISTS: Int32 = -3
let SAL_ERR_NOT_EMPTY: Int32 = -4
let SAL_ERR_PERMISSION: Int32 = -5
let SAL_ERR_PASSWORD_REQUIRED: Int32 = -7
let SAL_ERR_BAD_PASSWORD: Int32 = -8
let SAL_VFS_LOCAL: Int32 = 1
let SAL_VFS_ZIP: Int32 = 2
let SAL_VFS_TAR: Int32 = 3
let SAL_VFS_FTP: Int32 = 4
let SAL_VFS_SFTP: Int32 = 5
let SAL_VFS_7Z: Int32 = 6
let SAL_VFS_RAR: Int32 = 7
let SAL_VFS_GZ: Int32 = 8
let SAL_FLAG_DIR: UInt32 = 1
let SAL_FLAG_LINK: UInt32 = 2
let SAL_FLAG_HIDDEN: UInt32 = 4
let SAL_FLAG_READONLY: UInt32 = 8
let SAL_FLAG_ENCRYPTED: UInt32 = 16
let SAL_ENC_SHIFT: UInt32 = 5
let SAL_ENC_MASK: UInt32 = 0x7
let SAL_ENC_ZIPCRYPTO: UInt32 = 1
let SAL_ENC_AES128: UInt32 = 2
let SAL_ENC_AES192: UInt32 = 3
let SAL_ENC_AES256: UInt32 = 4
let SAL_OVERWRITE_ASK: Int32 = 0
let SAL_OVERWRITE_OVERWRITE: Int32 = 1
let SAL_OVERWRITE_SKIP: Int32 = 2
let SAL_FIND_SUBDIRS: UInt32 = 1
let SAL_FIND_INCLUDE_DIRS: UInt32 = 2
let SAL_FIND_CONTENT: UInt32 = 4
let SAL_FIND_CASE: UInt32 = 8
let SAL_FIND_WHOLE_WORDS: UInt32 = 16
let SAL_FIND_REGEX: UInt32 = 32
let SAL_FIND_HEX: UInt32 = 64
let SAL_FIND_NAME_CONTAINS: UInt32 = 128
let SAL_FIND_ARCHIVES: UInt32 = 256

// MARK: - Cesty ve VFS

/// Spojí adresář a jméno ve stylu VFS (kořen bez dvojitého lomítka).
func joinPath(_ dir: String, _ name: String) -> String {
    if dir == "/" || dir.isEmpty {
        return "/" + name
    }
    return dir.hasSuffix("/") ? dir + name : dir + "/" + name
}

/// Je cesta adresářem `directory` nebo leží uvnitř něj?
/// - Parameters:
///   - path: zkoumaná cesta
///   - directory: adresář (bez koncového lomítka; kořen "/" obsahuje vše)
func isPath(_ path: String, inside directory: String) -> Bool {
    directory == "/" || path == directory || path.hasPrefix(directory + "/")
}

/// Nadřazený adresář cesty (kořen zůstává "/").
func parentPath(_ path: String) -> String {
    let parent = (path as NSString).deletingLastPathComponent
    return parent.isEmpty ? "/" : parent
}

/// Poslední složka cesty.
func lastComponent(_ path: String) -> String {
    (path as NSString).lastPathComponent
}

/// Jedna položka výpisu adresáře.
struct Item: Equatable {
    let name: String
    let size: UInt64
    let mtime: Int64
    let flags: UInt32

    var isDir: Bool { flags & SAL_FLAG_DIR != 0 }
    var isLink: Bool { flags & SAL_FLAG_LINK != 0 }
    /// Skutečný adresář (ne odkaz na adresář): jen ten má vlastní obsah,
    /// který se prochází a počítá. `isDir` platí i pro odkaz na adresář.
    var isRealDir: Bool { isDir && !isLink }
    /// Slovní druh položky pro dotazy („smazat soubor …“).
    var kindNoun: String { isLink ? tr("odkaz") : isDir ? tr("adresář") : tr("soubor") }
    var isHidden: Bool { flags & SAL_FLAG_HIDDEN != 0 }
    var isReadonly: Bool { flags & SAL_FLAG_READONLY != 0 }
    var isEncrypted: Bool { flags & SAL_FLAG_ENCRYPTED != 0 }
    /// Kód metody šifrování (SAL_ENC_*), 0 = nešifrováno.
    var encryptionMethod: UInt32 { (flags >> SAL_ENC_SHIFT) & SAL_ENC_MASK }
}

/// Chyba jádra: numerický kód + text.
enum CoreError: LocalizedError {
    case code(Int32, String)

    var errorDescription: String? {
        switch self {
        case .code(let code, let message):
            if code == SAL_ERR_EXISTS {
                return tr("%@ (cíl už existuje)", message)
            }
            return message.isEmpty ? tr("Chyba jádra (%@).", String(code)) : message
        }
    }

    /// Chybí heslo k šifrované položce archivu?
    var isPasswordRequired: Bool {
        if case .code(let code, _) = self, code == SAL_ERR_PASSWORD_REQUIRED { return true }
        return false
    }

    /// Bylo zadané heslo k archivu chybné?
    var isBadPassword: Bool {
        if case .code(let code, _) = self, code == SAL_ERR_BAD_PASSWORD { return true }
        return false
    }

    /// Je to odepřený přístup (práva souboru, ochrana soukromí macOS)?
    var isPermissionDenied: Bool {
        if case .code(let code, _) = self, code == SAL_ERR_PERMISSION { return true }
        return false
    }

    /// Je to konflikt existujícího cíle (UI se pak ptá na přepsání)?
    var isExistsConflict: Bool {
        if case .code(let code, _) = self, code == SAL_ERR_EXISTS { return true }
        return false
    }
}

/// Otevřený souborový systém (lokální, archiv, FTP, SFTP).
final class Vfs {
    /// C handle z jádra (nesmí být nikdy NULL).
    let ptr: UnsafeMutablePointer<SalVfs>
    /// Popisek pro titulek panelu (vyplněný při vytvoření).
    let label: String

    private init(ptr: UnsafeMutablePointer<SalVfs>, label: String) {
        self.ptr = ptr
        self.label = label
    }

    deinit {
        sal_vfs_close(ptr)
    }

    // Vytvoření handle z výstupu open/connect funkcí + načtení popisku.
    private static func wrap(_ raw: UnsafeMutablePointer<SalVfs>?) -> Vfs? {
        guard let raw else { return nil }
        var buffer = [CChar](repeating: 0, count: 1024)
        _ = sal_vfs_label(raw, &buffer, 1024)
        let label = String(cString: buffer)
        return Vfs(ptr: raw, label: label)
    }

    /// Lokální disk s kořenem „/“ sdílený celou aplikací. Jedna instance pro
    /// všechny panely: identita VFS pak znamená „totéž úložiště“ (historie
    /// panelu, sdílení lokace mezi panely).
    static let localDisk: Vfs = openLocal(root: nil)!

    /// Lokální disk; root nil = celý disk.
    static func openLocal(root: String?) -> Vfs? {
        if let root {
            return root.withCString { wrap(sal_open_local($0)) }
        }
        return wrap(sal_open_local(nil))
    }

    /// ZIP archiv jako VFS; archiv, který nejde přečíst, hodí chybu
    /// s popisem problému od jádra (poškozený archiv, chybí ZIP64…).
    static func openZipChecked(path: String) throws -> Vfs {
        let errSize = 1024
        var err = [CChar](repeating: 0, count: errSize)
        guard let vfs = path.withCString({ wrap(sal_open_zip($0, &err, errSize)) }) else {
            throw CoreError.code(SAL_ERR_GENERIC, String(cString: err))
        }
        return vfs
    }

    /// ZIP archiv jako VFS; nil = nejde otevřít.
    static func openZip(path: String) -> Vfs? {
        try? openZipChecked(path: path)
    }

    /// Otevře soubor na disku jako archivní VFS (ZIP, TAR, 7z, RAR), pokud to
    /// archiv je (formát pozná jádro podle obsahu); nil = není archiv. Archiv,
    /// který nejde přečíst, hodí chybu s popisem problému (UI ho pak nepředá
    /// potichu jiné aplikaci); 7z a RAR se šifrovanými hlavičkami bez hesla
    /// (nebo s chybným) hodí chybu s kódem SAL_ERR_PASSWORD_REQUIRED /
    /// SAL_ERR_BAD_PASSWORD – volající se zeptá a zkusí to znovu s `password`.
    /// - Parameters:
    ///   - path: lokální cesta k souboru
    ///   - password: heslo (nutné u šifrovaných hlaviček, jinak platí pro čtení
    ///     šifrovaných souborů); nil = bez hesla
    static func openArchiveChecked(path: String, password: String? = nil) throws -> Vfs? {
        let errSize = 1024
        var err = [CChar](repeating: 0, count: errSize)
        var code: Int32 = SAL_OK
        // Prázdné heslo jádro bere jako „bez hesla“.
        let raw = path.withCString { pathC in
            (password ?? "").withCString { sal_open_archive(pathC, $0, &code, &err, errSize) }
        }
        guard let vfs = wrap(raw) else {
            if code == SAL_OK { return nil }
            throw CoreError.code(code, String(cString: err))
        }
        // Heslo zadané při otevření zná i UI (ensurePassword se pak už neptá);
        // jádro ho už má.
        vfs.password = password
        return vfs
    }

    /// Jako openArchiveChecked, ale archiv, který nejde otevřít, vrací nil.
    static func openArchive(path: String) -> Vfs? {
        (try? openArchiveChecked(path: path)) ?? nil
    }

    /// Připojení FTP; hodí chybu s textem od jádra.
    static func connectFtp(host: String, port: UInt16, user: String,
                           password: String, timeout: Double) throws -> Vfs {
        var err = [CChar](repeating: 0, count: 1024)
        let raw = host.withCString { hostC -> UnsafeMutablePointer<SalVfs>? in
            user.withCString { userC in
                password.withCString { passC in
                    sal_connect_ftp(hostC, port, userC, passC, timeout, &err, 1024)
                }
            }
        }
        guard let raw else {
            throw CoreError.code(SAL_ERR_GENERIC, String(cString: err))
        }
        return wrap(raw)!
    }

    /// Připojení SFTP; hodí chybu s textem od jádra.
    static func connectSftp(host: String, port: UInt16, user: String,
                            password: String, timeout: Double) throws -> Vfs {
        var err = [CChar](repeating: 0, count: 1024)
        let raw = host.withCString { hostC -> UnsafeMutablePointer<SalVfs>? in
            user.withCString { userC in
                password.withCString { passC in
                    sal_connect_sftp(hostC, port, userC, passC, timeout, &err, 1024)
                }
            }
        }
        guard let raw else {
            throw CoreError.code(SAL_ERR_GENERIC, String(cString: err))
        }
        return wrap(raw)!
    }

    /// Připojení SFTP soukromým klíčem ze souboru (passphrase prázdná = klíč bez hesla).
    static func connectSftpKey(host: String, port: UInt16, user: String, keyPath: String,
                               passphrase: String, timeout: Double) throws -> Vfs {
        var err = [CChar](repeating: 0, count: 1024)
        let raw = host.withCString { hostC -> UnsafeMutablePointer<SalVfs>? in
            user.withCString { userC in
                keyPath.withCString { keyC in
                    passphrase.withCString { passC in
                        sal_connect_sftp_key(hostC, port, userC, keyC, passC, timeout, &err, 1024)
                    }
                }
            }
        }
        guard let raw else {
            throw CoreError.code(SAL_ERR_GENERIC, String(cString: err))
        }
        return wrap(raw)!
    }

    /// Připojení SFTP klíči ze ssh-agenta.
    static func connectSftpAgent(host: String, port: UInt16, user: String, timeout: Double) throws -> Vfs {
        var err = [CChar](repeating: 0, count: 1024)
        let raw = host.withCString { hostC -> UnsafeMutablePointer<SalVfs>? in
            user.withCString { userC in
                sal_connect_sftp_agent(hostC, port, userC, timeout, &err, 1024)
            }
        }
        guard let raw else {
            throw CoreError.code(SAL_ERR_GENERIC, String(cString: err))
        }
        return wrap(raw)!
    }

    /// Druh VFS (pro rozhodování UI – např. zakázání zápisu do archivu).
    var kind: Int32 { sal_vfs_kind(ptr) }

    /// Je to archiv otevřený ze souboru (ZIP, TAR, 7z, RAR, samostatný gzip)?
    var isArchive: Bool { [SAL_VFS_ZIP, SAL_VFS_TAR, SAL_VFS_7Z, SAL_VFS_RAR, SAL_VFS_GZ].contains(kind) }

    /// Podporuje zápis (archivy ne).
    var writable: Bool { sal_vfs_writable(ptr) != 0 }

    /// Má adresář `dir` koš? Jen lokální disk (archivy a FTP/SFTP koš nemají,
    /// realPath je pro ně nil) a na něm rozhoduje svazek: některé koš nemají
    /// (pCloud Drive a jiné síťové disky, svazek Time Machine) a systém pro ně
    /// adresář koše odmítne určit – mazat tam jde jen trvale.
    func hasTrash(for dir: String) -> Bool {
        guard let path = realPath(dir) else { return false }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        // create: false – jen dotaz, adresář koše se nezakládá.
        return (try? FileManager.default.url(for: .trashDirectory, in: .userDomainMask,
                                             appropriateFor: directory, create: false)) != nil
    }

    /// Adresáře, které mají koš. Na koš se ptá jednou na svazek (podle čísla
    /// zařízení) – okno Hledat může mazat položky z tisíců adresářů.
    func trashDirectories(among dirs: Set<String>) -> Set<String> {
        var byDevice: [dev_t: Bool] = [:]
        return dirs.filter { dir in
            var info = stat()
            // Bez čísla zařízení (cesta mimo lokální disk, chyba) rozhodne přímý dotaz.
            guard let path = realPath(dir), stat(path, &info) == 0 else { return hasTrash(for: dir) }
            if let known = byDevice[info.st_dev] { return known }
            let result = hasTrash(for: dir)
            byDevice[info.st_dev] = result
            return result
        }
    }

    /// Heslo zadané pro šifrované položky (nil = zatím nezadáno).
    private(set) var password: String?

    /// Obsahuje VFS šifrované položky (zaheslovaný archiv)?
    var hasEncrypted: Bool { sal_vfs_has_encrypted(ptr) != 0 }

    /// Nastaví heslo pro čtení šifrovaných položek (předá ho jádru).
    func setPassword(_ newPassword: String?) {
        password = newPassword
        if let newPassword {
            _ = newPassword.withCString { sal_vfs_set_password(ptr, $0) }
        } else {
            _ = sal_vfs_set_password(ptr, nil)
        }
    }

    /// Reálná cesta na disku pro cestu ve VFS; nil u archivů a vzdálených VFS.
    /// Lokální VFS s omezeným kořenem má kořen v popisku (viz local.rs label()).
    func realPath(_ path: String) -> String? {
        guard kind == SAL_VFS_LOCAL else { return nil }
        if label == "/" || label.isEmpty {
            return path
        }
        return path == "/" ? label : label + path
    }

    /// Výpis adresáře; chybu vrací jako CoreError.
    func list(_ path: String) throws -> [Item] {
        var itemsPtr: UnsafeMutablePointer<SalItem>? = nil
        var count: Int = 0
        var err = [CChar](repeating: 0, count: 1024)
        let code = path.withCString { pathC in
            sal_vfs_list(ptr, pathC, &itemsPtr, &count, &err, 1024)
        }
        guard code == SAL_OK else {
            throw CoreError.code(code, String(cString: err))
        }
        guard let base = itemsPtr else { return [] }
        var items: [Item] = []
        items.reserveCapacity(count)
        for index in 0..<count {
            let raw = base[index]
            items.append(Item(
                name: String(cString: raw.name),
                size: raw.size,
                mtime: raw.mtime,
                flags: raw.flags
            ))
        }
        sal_free_items(base, count)
        return items
    }

    /// Je položka adresářem?
    func isDir(_ path: String) -> Bool {
        var out: Int32 = 0
        var err = [CChar](repeating: 0, count: 1024)
        let code = path.withCString { sal_vfs_is_dir(ptr, $0, &out, &err, 1024) }
        return code == SAL_OK && out != 0
    }

    /// Existuje položka?
    func exists(_ path: String) -> Bool {
        var out: Int32 = 0
        var err = [CChar](repeating: 0, count: 1024)
        let code = path.withCString { sal_vfs_exists(ptr, $0, &out, &err, 1024) }
        return code == SAL_OK && out != 0
    }

    /// Volné místo (nil = nelze zjistit).
    func freeSpace(_ path: String) -> Int64? {
        let value = path.withCString { sal_vfs_free_space(ptr, $0) }
        return value < 0 ? nil : value
    }

    func mkdir(_ path: String) throws {
        var err = [CChar](repeating: 0, count: 1024)
        let code = path.withCString { sal_mkdir(ptr, $0, &err, 1024) }
        guard code == SAL_OK else { throw CoreError.code(code, String(cString: err)) }
    }

    func rename(dir: String, oldName: String, newName: String) throws {
        var err = [CChar](repeating: 0, count: 1024)
        let code = dir.withCString { dirC in
            oldName.withCString { oldC in
                newName.withCString { newC in
                    sal_rename(ptr, dirC, oldC, newC, &err, 1024)
                }
            }
        }
        guard code == SAL_OK else { throw CoreError.code(code, String(cString: err)) }
    }
}

// ---------------------------------------------------------------------------
// Progress + cancel předávané přes C callback
// ---------------------------------------------------------------------------

/// V čem operace hlásí průběh (určuje text dialogu průběhu).
enum ProgressUnit {
    /// Přenesené bajty (kopírování, přesun, balení, rozbalení).
    case bytes
    /// Zpracované položky (mazání, počítání velikosti, změna atributů).
    case items
}

/// Stav běžící operace: progres a příznak zrušení.
final class ProgressState {
    private let lock = NSLock()
    private var cancelledFlag = false
    private var done: UInt64 = 0
    private var total: UInt64 = 0

    /// Zruší běžící operaci (z UI tlačítka).
    func cancel() {
        lock.lock()
        cancelledFlag = true
        lock.unlock()
    }

    /// Byla operace zrušena?
    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelledFlag
    }

    /// Aktuální stav progresu pro zobrazení.
    func snapshot() -> (done: UInt64, total: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        return (done, total)
    }

    /// Aktualizace průběhu z pracovního vlákna (C callback i operace ve Swiftu);
    /// false = požadavek zrušení.
    @discardableResult
    func update(done: UInt64, total: UInt64) -> Bool {
        lock.lock()
        self.done = done
        self.total = total
        let cancel = cancelledFlag
        lock.unlock()
        return !cancel
    }
}

/// Sestaví C strukturu SalProgress napojenou na state.
func makeProgress(_ state: ProgressState) -> SalProgress {
    let user = Unmanaged.passUnretained(state).toOpaque()
    let callback: @convention(c) (UnsafeMutableRawPointer?, UInt64, UInt64) -> Int32 = { user, done, total in
        guard let user else { return 1 }
        let state = Unmanaged<ProgressState>.fromOpaque(user).takeUnretainedValue()
        return state.update(done: done, total: total) ? 1 : 0
    }
    return SalProgress(on_progress: callback, user: user)
}

/// Převod seznamu jmen na C pole ukazatelů platné po dobu body.
func withNameArray<R>(_ names: [String],
                      _ body: (UnsafeMutablePointer<UnsafePointer<CChar>?>, Int) -> R) -> R {
    // C řetězce alokované strdup; uvolní se po dokončení volání jádra.
    let buffers: [UnsafeMutablePointer<CChar>] = names.map { strdup($0)! }
    var pointerArray = buffers.map { UnsafePointer<CChar>?($0) }
    defer {
        for ptr in buffers { free(ptr) }
    }
    return pointerArray.withUnsafeMutableBufferPointer { buffer in
        body(buffer.baseAddress!, names.count)
    }
}

// ---------------------------------------------------------------------------
// Operace jádra (copy/move/delete/find/pack) s progresem a zrušením
// ---------------------------------------------------------------------------

/// Režim přepsání (odpovídá SAL_OVERWRITE_*).
enum OverwriteMode {
    case ask
    case overwrite
    case skip

    var raw: Int32 {
        switch self {
        case .ask: return SAL_OVERWRITE_ASK
        case .overwrite: return SAL_OVERWRITE_OVERWRITE
        case .skip: return SAL_OVERWRITE_SKIP
        }
    }
}

/// C signatura přenosu (sal_copy / sal_move mají stejné parametry).
private typealias CoreTransferFunction = (
    UnsafeMutablePointer<SalVfs>?, UnsafePointer<CChar>?, UnsafePointer<UnsafePointer<CChar>?>?, Int,
    UnsafeMutablePointer<SalVfs>?, UnsafePointer<CChar>?, UnsafePointer<UnsafePointer<CChar>?>?, Int32,
    UnsafePointer<SalProgress>?, UnsafeMutablePointer<CChar>?, Int
) -> Int32

/// Přenos položek mezi dvěma VFS (kopírování/přesun).
/// - Parameters:
///   - move: přesunout místo kopírování
///   - names: jména položek ve zdrojovém adresáři `srcDir`
///   - dstNames: jména položek v cílovém adresáři `dstDir` ve stejném pořadí
///     (F5/F6 s cílem „adresář/nové-jméno“); nil = původní jména
func coreTransfer(move: Bool, src: Vfs, srcDir: String, names: [String], dst: Vfs, dstDir: String,
                  dstNames: [String]? = nil, overwrite: OverwriteMode, state: ProgressState) throws {
    let function: CoreTransferFunction = move ? sal_move : sal_copy
    var err = [CChar](repeating: 0, count: 1024)
    var progress = makeProgress(state)
    // Volání jádra s polem cílových jmen (nil = NULL, tedy původní jména).
    func call(_ dstNamesPtr: UnsafePointer<UnsafePointer<CChar>?>?) -> Int32 {
        srcDir.withCString { srcDirC in
            dstDir.withCString { dstDirC in
                withNameArray(names) { namesPtr, count in
                    withUnsafePointer(to: &progress) { progressPtr in
                        function(src.ptr, srcDirC, namesPtr, count, dst.ptr, dstDirC, dstNamesPtr,
                                 overwrite.raw, progressPtr, &err, 1024)
                    }
                }
            }
        }
    }
    let code = dstNames.map { withNameArray($0) { dstNamesPtr, _ in call(dstNamesPtr) } } ?? call(nil)
    guard code == SAL_OK else { throw CoreError.code(code, String(cString: err)) }
}

/// Kopírování položek mezi dvěma VFS.
func coreCopy(src: Vfs, srcDir: String, names: [String], dst: Vfs, dstDir: String,
              overwrite: OverwriteMode, state: ProgressState) throws {
    try coreTransfer(move: false, src: src, srcDir: srcDir, names: names, dst: dst, dstDir: dstDir,
                     overwrite: overwrite, state: state)
}

/// Přesun položek mezi dvěma VFS.
func coreMove(src: Vfs, srcDir: String, names: [String], dst: Vfs, dstDir: String,
              overwrite: OverwriteMode, state: ProgressState) throws {
    try coreTransfer(move: true, src: src, srcDir: srcDir, names: names, dst: dst, dstDir: dstDir,
                     overwrite: overwrite, state: state)
}

/// Mazání položek ve VFS.
func coreDelete(vfs: Vfs, dir: String, names: [String], state: ProgressState) throws {
    var err = [CChar](repeating: 0, count: 1024)
    var progress = makeProgress(state)
    let code = dir.withCString { dirC in
        withNameArray(names) { namesPtr, count in
            withUnsafePointer(to: &progress) { progressPtr in
                sal_delete(vfs.ptr, dirC, namesPtr, count, progressPtr, &err, 1024)
            }
        }
    }
    guard code == SAL_OK else { throw CoreError.code(code, String(cString: err)) }
}

/// Text potvrzení mazání a skutečný způsob mazání (sdílí hlavní okno
/// i okno hledání).
/// - Parameters:
///   - items: mazané položky (pro popis „soubor „x““ / „N označených položek“)
///   - vfs: VFS položek – koš je jen na lokálním disku
///   - dirs: adresáře položek ve VFS (koš nemusí mít všechny – viz Vfs.hasTrash)
///   - toTrash: požadováno smazání do koše (F8 / Delete), jinak trvale
///   - verb: sloveso v textu, už přeložené volajícím (tr("smazat"), tr("odstranit"))
/// - Returns: text dialogu a adresáře, jejichž položky půjdou do koše (z ostatních
///   se maže trvale)
func deleteConfirmation(items: [Item], vfs: Vfs, dirs: Set<String>, toTrash: Bool,
                        verb: String) -> (text: String, trashDirs: Set<String>) {
    let trashDirs = toTrash ? vfs.trashDirectories(among: dirs) : []
    let what = items.count == 1
        ? tr("%@ „%@“", items[0].kindNoun, items[0].name)
        : plural(items.count, "označenou položku", "označené položky", "označených položek")
    // U trvalého mazání text uvede i proč, když byl požadován koš, ale není kam.
    let text: String
    if !toTrash {
        text = tr("Opravdu trvale %@ %@?\nPoložky se nepřesunou do koše.", verb, what)
    } else if trashDirs.isEmpty {
        text = tr("Opravdu %@ %@?\nZde koš není – mazání je trvalé.", verb, what)
    } else if trashDirs.count < dirs.count {
        text = tr("Opravdu %@ %@?\nPoložky na discích bez koše se smažou trvale, ostatní se přesunou do koše.", verb, what)
    } else {
        text = tr("Opravdu přesunout %@ do koše?", what)
    }
    return (text, trashDirs)
}

/// Smazání položek do koše, nebo trvale (jediný vstupní bod pro oba způsoby).
/// - Parameters:
///   - vfs: VFS položek
///   - dir: adresář položek ve VFS
///   - names: jména položek v adresáři
///   - useTrash: přesunout do koše (jen adresář, který koš má – viz deleteConfirmation)
///   - state: progres a zrušení
func coreRemove(vfs: Vfs, dir: String, names: [String], useTrash: Bool, state: ProgressState) throws {
    if useTrash {
        try coreTrash(vfs: vfs, dir: dir, names: names, state: state)
    } else {
        try coreDelete(vfs: vfs, dir: dir, names: names, state: state)
    }
}

/// Přesun položek lokálního VFS do koše (jako ⌘⌫ ve Finderu); progres je
/// počet položek, zrušení se kontroluje mezi nimi.
private func coreTrash(vfs: Vfs, dir: String, names: [String], state: ProgressState) throws {
    let total = UInt64(names.count)
    for (index, name) in names.enumerated() {
        guard state.update(done: UInt64(index), total: total) else {
            throw CoreError.code(SAL_ERR_CANCELLED, "")
        }
        // realPath je nil jen mimo lokální disk (sem se díky Vfs.hasTrash nedostane).
        guard let path = vfs.realPath(joinPath(dir, name)) else {
            throw CoreError.code(SAL_ERR_GENERIC, tr("Do koše lze přesouvat jen položky na lokálním disku."))
        }
        // trashItem přesouvá samotný odkaz, ne jeho cíl (poslední složku
        // cesty nesleduje), takže smazání odkazu na adresář cíl nezasáhne.
        do {
            try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
        } catch {
            throw CoreError.code(SAL_ERR_GENERIC, tr("Nelze přesunout do koše „%@“: %@", name, error.localizedDescription))
        }
    }
    state.update(done: total, total: total)
}

/// Šifrování nově vytvářeného ZIP archivu (odpovídá SAL_ZIP_ENC_*).
enum ZipEncryption {
    case none
    /// WinZip AES-256 – doporučeno.
    case aes256(String)
    /// Tradiční ZipCrypto – slabé, jen kvůli kompatibilitě.
    case zipCrypto(String)

    var code: Int32 {
        switch self {
        case .none: return 0
        case .aes256: return 1
        case .zipCrypto: return 2
        }
    }

    var password: String {
        switch self {
        case .none: return ""
        case .aes256(let password), .zipCrypto(let password): return password
        }
    }
}

/// Vytvoření ZIP archivu z položek libovolného VFS (volitelně se šifrováním).
func corePackZip(src: Vfs, srcDir: String, names: [String], dest: String,
                 encryption: ZipEncryption = .none, state: ProgressState) throws {
    var err = [CChar](repeating: 0, count: 1024)
    var progress = makeProgress(state)
    let code = srcDir.withCString { srcDirC in
        dest.withCString { destC in
            withNameArray(names) { namesPtr, count in
                withUnsafePointer(to: &progress) { progressPtr in
                    encryption.password.withCString { passwordC in
                        sal_pack_zip(src.ptr, srcDirC, namesPtr, count, destC,
                                        encryption.code, passwordC, progressPtr, &err, 1024)
                    }
                }
            }
        }
    }
    guard code == SAL_OK else { throw CoreError.code(code, String(cString: err)) }
}

/// Vytvoření 7z archivu (LZMA2) z položek libovolného VFS.
/// - Parameters:
///   - src, srcDir, names: zdrojové VFS, adresář a jména vybraných položek
///   - dest: cílový archiv na lokálním disku
///   - password: heslo pro AES-256; nil = bez šifrování
///   - encryptNames: šifrovat i jména souborů (jen s heslem)
///   - state: průběh a zrušení
func corePack7z(src: Vfs, srcDir: String, names: [String], dest: String,
                password: String?, encryptNames: Bool, state: ProgressState) throws {
    var err = [CChar](repeating: 0, count: 1024)
    var progress = makeProgress(state)
    let code = srcDir.withCString { srcDirC in
        dest.withCString { destC in
            withNameArray(names) { namesPtr, count in
                withUnsafePointer(to: &progress) { progressPtr in
                    (password ?? "").withCString { passwordC in
                        sal_pack_7z(src.ptr, srcDirC, namesPtr, count, destC, passwordC,
                                    encryptNames ? 1 : 0, progressPtr, &err, 1024)
                    }
                }
            }
        }
    }
    guard code == SAL_OK else { throw CoreError.code(code, String(cString: err)) }
}

/// Vytvoření archivu TAR nebo TAR.GZ z položek libovolného VFS (bez šifrování).
/// - Parameters:
///   - src, srcDir, names: zdrojové VFS, adresář a jména vybraných položek
///   - dest: cílový archiv na lokálním disku
///   - gzip: komprimovat gzipem (.tar.gz)
///   - state: průběh a zrušení
func corePackTar(src: Vfs, srcDir: String, names: [String], dest: String, gzip: Bool, state: ProgressState) throws {
    var err = [CChar](repeating: 0, count: 1024)
    var progress = makeProgress(state)
    let code = srcDir.withCString { srcDirC in
        dest.withCString { destC in
            withNameArray(names) { namesPtr, count in
                withUnsafePointer(to: &progress) { progressPtr in
                    sal_pack_tar(src.ptr, srcDirC, namesPtr, count, destC, gzip ? 1 : 0, progressPtr, &err, 1024)
                }
            }
        }
    }
    guard code == SAL_OK else { throw CoreError.code(code, String(cString: err)) }
}

/// Výsledek hledání – jedna položka.
struct FindResult {
    /// Archiv, ve kterém položka leží (cesta ve prohledávaném VFS); nil =
    /// položka přímo ve VFS.
    let archive: String?
    /// Cesta položky ve VFS; u položky z archivu cesta uvnitř archivu.
    let path: String
    let item: Item
}

/// Sběrač výsledků hledání (thread-safe).
final class FindCollector {
    private let lock = NSLock()
    private var items: [FindResult] = []
    private var dir = ""
    /// Archiv, jehož VFS se právě prohledává napřímo (viz `coreFindEx`): nálezy
    /// bez vlastního archivu ho převezmou. Čte i zapisuje jen vlákno hledání.
    var baseArchive: String?

    func append(_ result: FindResult) {
        lock.lock()
        items.append(result)
        lock.unlock()
    }

    func snapshot() -> [FindResult] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }

    /// Výsledky od indexu `from` (přírůstkové čtení během hledání).
    func items(from index: Int) -> [FindResult] {
        lock.lock()
        defer { lock.unlock() }
        return index < items.count ? Array(items[index...]) : []
    }

    /// Právě prohledávaný adresář (pro stavový řádek dialogu Hledat).
    var currentDir: String {
        get {
            lock.lock()
            defer { lock.unlock() }
            return dir
        }
        set {
            lock.lock()
            dir = newValue
            lock.unlock()
        }
    }
}

/// Volby hledání odpovídající dialogu Find Salamandera.
struct FindSpec {
    /// Maska jmen (skupiny `;`, vyloučení `|`; bez * ? . = „obsahuje“).
    var mask: String
    /// Včetně podadresářů.
    var subdirs: Bool
    /// Prohledat i archivy na lokálním disku (ZIP, TAR, TAR.GZ, GZ, 7z, RAR podle přípony).
    var archives = false
    /// Hledaný obsah (nil = bez hledání v souboru); u HEX režimu už bajty.
    var content: [UInt8]?
    var caseSensitive: Bool
    var wholeWords: Bool
    var regex: Bool
    var hex: Bool
}

/// C callback hledání: každou nalezenou položku přidá do sběrače (`user` = FindCollector).
private let findFoundCallback: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?, UnsafePointer<CChar>?, UInt64, Int64, UInt32) -> Void = { user, archive, path, size, mtime, flags in
    guard let user, let path else { return }
    let collector = Unmanaged<FindCollector>.fromOpaque(user).takeUnretainedValue()
    let pathString = String(cString: path)
    let name = pathString.split(separator: "/").last.map(String.init) ?? pathString
    // Archiv hlásí jádro u položek nalezených uvnitř archivu; jinak platí
    // archiv, jehož VFS se právě prohledává (nil = běžná položka).
    let archiveString = archive.map { String(cString: $0) } ?? collector.baseArchive
    collector.append(FindResult(archive: archiveString, path: pathString,
                                item: Item(name: name, size: size, mtime: mtime, flags: flags)))
}

/// Hledání podle masky; výsledky hromadí do předaného sběrače.
func coreFind(vfs: Vfs, root: String, mask: String, includeDirs: Bool,
              state: ProgressState, collector: FindCollector) throws {
    var err = [CChar](repeating: 0, count: 1024)
    var progress = makeProgress(state)

    let user = Unmanaged.passUnretained(collector).toOpaque()

    let code = root.withCString { rootC in
        mask.withCString { maskC in
            withUnsafePointer(to: &progress) { progressPtr in
                sal_find(vfs.ptr, rootC, maskC, includeDirs ? 1 : 0,
                         progressPtr, findFoundCallback, user, &err, 1024)
            }
        }
    }
    guard code == SAL_OK else { throw CoreError.code(code, String(cString: err)) }
}

/// Hledání s volbami dialogu Find v jednom výchozím adresáři.
/// - Parameters:
///   - vfs: prohledávaný souborový systém
///   - root: výchozí adresář (VFS cesta)
///   - spec: maska a volby hledání
///   - state: progress (zrušení hledání)
///   - collector: sběrač výsledků a právě prohledávaného adresáře
///   - archive: `vfs` je archiv otevřený z této cesty – nálezy ji ponesou
///     jako svůj archiv (nil = běžné hledání)
/// - Returns: počet přeskočených chyb (nečitelné adresáře/soubory, poškozené archivy)
@discardableResult
func coreFindEx(vfs: Vfs, root: String, spec: FindSpec, state: ProgressState,
                collector: FindCollector, archive: String? = nil) throws -> UInt64 {
    collector.baseArchive = archive
    var err = [CChar](repeating: 0, count: 1024)
    var progress = makeProgress(state)
    var errors: UInt64 = 0

    // Příznaky SAL_FIND_*; adresáře se hlásí vždy (při hledání v obsahu je jádro vynechá).
    var flags = SAL_FIND_INCLUDE_DIRS | SAL_FIND_NAME_CONTAINS
    if spec.subdirs { flags |= SAL_FIND_SUBDIRS }
    if spec.archives { flags |= SAL_FIND_ARCHIVES }
    let content = spec.content ?? []
    if !content.isEmpty {
        flags |= SAL_FIND_CONTENT
        if spec.caseSensitive { flags |= SAL_FIND_CASE }
        if spec.wholeWords { flags |= SAL_FIND_WHOLE_WORDS }
        if spec.regex { flags |= SAL_FIND_REGEX }
        if spec.hex { flags |= SAL_FIND_HEX }
    }

    // C callback aktuálního adresáře pro stavový řádek (nálezy viz findFoundCallback).
    let user = Unmanaged.passUnretained(collector).toOpaque()
    let dirCallback: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?) -> Void = { user, path in
        guard let user, let path else { return }
        Unmanaged<FindCollector>.fromOpaque(user).takeUnretainedValue().currentDir = String(cString: path)
    }

    let code = root.withCString { rootC in
        spec.mask.withCString { maskC in
            content.withUnsafeBufferPointer { contentPtr in
                withUnsafePointer(to: &progress) { progressPtr in
                    sal_find_ex(vfs.ptr, rootC, maskC, flags, contentPtr.baseAddress, content.count,
                                progressPtr, findFoundCallback, dirCallback, user, &errors, &err, 1024)
                }
            }
        }
    }
    guard code == SAL_OK else { throw CoreError.code(code, String(cString: err)) }
    return errors
}

/// Vyhodnotí masku jmen jádrem (stejná pravidla jako hledání: `*`, `?`, `#`,
/// skupiny `;`, vyloučení `|`, maska končící tečkou = jména bez přípony).
/// - Parameters:
///   - mask: skupina masek
///   - names: testovaná jména
/// - Returns: pro každé jméno, zda masce vyhovuje; chybná maska hodí chybu
func coreMaskSelect(mask: String, names: [String]) throws -> [Bool] {
    var err = [CChar](repeating: 0, count: 1024)
    var matches = [UInt8](repeating: 0, count: names.count)
    let code = mask.withCString { maskC in
        withNameArray(names) { namesPtr, count in
            sal_mask_select(maskC, namesPtr, count, &matches, &err, 1024)
        }
    }
    guard code == SAL_OK else { throw CoreError.code(code, String(cString: err)) }
    return matches.map { $0 != 0 }
}

/// Detekce archivu podle obsahu souboru (pro otevírání Enterem).
/// Vrací SAL_VFS_ZIP / SAL_VFS_TAR / SAL_VFS_7Z / SAL_VFS_RAR / SAL_VFS_GZ / 0.
func probeArchive(path: String) -> Int32 {
    path.withCString { sal_probe_archive($0) }
}

/// Šifrování souborů archivu na lokálním disku (ZIP, 7z, RAR; TAR a gzip
/// šifrování nemají) – čte jen hlavičky.
/// - Parameter path: lokální cesta k archivu
/// - Returns: druh archivu (SAL_VFS_*, i při chybě) a počty souborů podle
///   metody šifrování s několika cestami nešifrovaných souborů jako příkladem
///   (limit určuje jádro); chyba nese popis problému archivu, který nejde přečíst
func probeArchiveEncryption(path: String)
    -> (kind: Int32, result: Result<(summary: SalArchiveEncryption, plainExamples: [String]), CoreError>) {
    var summary = SalArchiveEncryption()
    let namesSize = 4096
    let errSize = 1024
    var names = [CChar](repeating: 0, count: namesSize)
    var err = [CChar](repeating: 0, count: errSize)
    let code = path.withCString { sal_archive_probe_encryption($0, &summary, &names, namesSize, &err, errSize) }
    // Druh archivu jádro vyplní i při chybě.
    let kind = Int32(summary.kind)
    guard code == SAL_OK else {
        return (kind, .failure(.code(code, String(cString: err))))
    }
    let examples = String(cString: names).split(separator: "\n").map(String.init)
    return (kind, .success((summary, examples)))
}

/// Formátuje velikost do lidsky čitelné podoby (B/KB/MB/GB…).
func formatSize(_ size: UInt64) -> String {
    let units = ["B", "KB", "MB", "GB", "TB"]
    var value = Double(size)
    var unit = 0
    while value >= 1024, unit < units.count - 1 {
        value /= 1024
        unit += 1
    }
    if unit == 0 {
        return "\(size) B"
    }
    return String(format: "%.1f %@", value, units[unit])
}

/// Je soukromý klíč chráněný heslem? nil = soubor nelze přečíst.
func sshKeyEncrypted(path: String) -> Bool? {
    switch path.withCString({ sal_ssh_key_encrypted($0) }) {
    case 1: return true
    case 0: return false
    default: return nil
    }
}

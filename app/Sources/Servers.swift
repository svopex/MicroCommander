// SPDX-FileCopyrightText: 2026 Open Samandarin Authors
// SPDX-License-Identifier: GPL-2.0-or-later

// Uložené FTP/SFTP servery: model, úložiště v UserDefaults, hesla v Klíčence
// a připojení serveru v panelu (nabídka disků ⌥F1/⌥F2, správa serverů).

import AppKit
import Security

/// Způsob ověření (FTP vždy heslo; u SFTP heslo, soubor s klíčem nebo ssh-agent).
enum ServerAuth: Int, Codable {
    case password = 0, keyFile = 1, agent = 2
}

/// Uložené připojení s volitelným heslem v Klíčence (FTP/SFTP server, sdílená složka).
protocol SavedConnection {
    /// Účet položky v Klíčence.
    var id: UUID { get }
    /// Ukládá se heslo do Klíčenky?
    var savePassword: Bool { get }
}

/// Uložený FTP/SFTP server. Heslo (u klíče heslo ke klíči) se v profilu nikdy
/// neukládá – jen volitelně v Klíčence pod `id`.
struct ServerProfile: Codable, Equatable, SavedConnection {
    var id = UUID()
    /// Název v nabídce; prázdný = „uživatel@server“.
    var name = ""
    var isSftp = false
    var host = ""
    var port: UInt16 = 21
    var user = "anonymous"
    var auth = ServerAuth.password
    /// Cesta k soukromému klíči (může začínat „~“).
    var keyPath = ""
    /// Ukládat heslo / heslo ke klíči do Klíčenky.
    var savePassword = false

    init() {}

    private enum CodingKeys: String, CodingKey {
        case id, name, isSftp, host, port, user, auth, keyPath, savePassword
    }

    /// Dekódování odolné vůči chybějícím klíčům (pole přidaná v novější verzi
    /// dostanou výchozí hodnotu, uložené servery se neztratí).
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try values.decodeIfPresent(String.self, forKey: .name) ?? ""
        isSftp = try values.decodeIfPresent(Bool.self, forKey: .isSftp) ?? false
        host = try values.decodeIfPresent(String.self, forKey: .host) ?? ""
        port = try values.decodeIfPresent(UInt16.self, forKey: .port) ?? ServerProfile.defaultPort(sftp: isSftp)
        user = try values.decodeIfPresent(String.self, forKey: .user) ?? ""
        auth = try values.decodeIfPresent(ServerAuth.self, forKey: .auth) ?? .password
        keyPath = try values.decodeIfPresent(String.self, forKey: .keyPath) ?? ""
        savePassword = try values.decodeIfPresent(Bool.self, forKey: .savePassword) ?? false
    }

    /// Výchozí port protokolu.
    static func defaultPort(sftp: Bool) -> UInt16 { sftp ? 22 : 21 }

    /// Skutečně použité ověření (FTP umí jen heslo).
    var effectiveAuth: ServerAuth { isSftp ? auth : .password }

    /// Název pro nabídky a seznam serverů.
    var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty { return trimmed }
        if host.isEmpty { return tr("Nový server") }
        return user.isEmpty ? host : "\(user)@\(host)"
    }

    /// Adresa ve tvaru URL (popis v nabídce); výchozí port se vynechá.
    var urlString: String {
        let scheme = isSftp ? "sftp" : "ftp"
        let userPart = user.isEmpty ? "" : user + "@"
        let portPart = port == ServerProfile.defaultPort(sftp: isSftp) ? "" : ":\(port)"
        return "\(scheme)://\(userPart)\(host)\(portPart)"
    }

    /// Cesta ke klíči s rozvinutou „~“.
    var expandedKeyPath: String {
        (keyPath.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath
    }

    /// Potřebuje připojení tajný údaj? Anonymní FTP a ssh-agent ne,
    /// klíč jen tehdy, když je chráněný heslem.
    var needsSecret: Bool {
        switch effectiveAuth {
        case .password: return isSftp || user != "anonymous"
        case .keyFile: return sshKeyEncrypted(path: expandedKeyPath) == true
        case .agent: return false
        }
    }

    /// Připojí se k serveru (blokující – volat mimo hlavní vlákno).
    /// - Parameters:
    ///   - secret: heslo uživatele, u klíče heslo ke klíči (jinak se ignoruje)
    ///   - timeout: časový limit připojení v sekundách
    func connect(secret: String, timeout: Double = 15) throws -> Vfs {
        switch (isSftp, effectiveAuth) {
        case (false, _):
            return try Vfs.connectFtp(host: host, port: port, user: user, password: secret, timeout: timeout)
        case (true, .password):
            return try Vfs.connectSftp(host: host, port: port, user: user, password: secret, timeout: timeout)
        case (true, .keyFile):
            return try Vfs.connectSftpKey(host: host, port: port, user: user, keyPath: expandedKeyPath,
                                          passphrase: secret, timeout: timeout)
        case (true, .agent):
            return try Vfs.connectSftpAgent(host: host, port: port, user: user, timeout: timeout)
        }
    }
}

/// Seznam uložených serverů v UserDefaults (JSON pod klíčem „servers“).
enum ServerStore {
    private static let key = "servers"

    /// Načte uložené servery (bez uložených nebo při nečitelných datech prázdný seznam).
    static func load() -> [ServerProfile] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([ServerProfile].self, from: data)) ?? []
    }

    /// Uloží servery a oznámí změnu nabídce disků.
    static func save(_ servers: [ServerProfile]) {
        guard let data = try? JSONEncoder().encode(servers) else { return }
        UserDefaults.standard.set(data, forKey: key)
        NotificationCenter.default.post(name: PlaceStore.changed, object: nil)
    }
}

/// Hesla uložených připojení v Klíčence (generic password, účet = UUID profilu).
/// Každý druh připojení má vlastní službu, aby byly položky v Klíčence
/// srozumitelně pojmenované.
struct ServerKeychain {
    /// Služba (a popisek) položek v Klíčence.
    let service: String

    /// Hesla FTP/SFTP serverů.
    static let ftp = ServerKeychain(service: "MicroCommander FTP/SFTP")
    /// Hesla sdílených složek sítě Windows (SMB).
    static let network = ServerKeychain(service: "MicroCommander SMB")

    /// Automatický běh (self-test, kontrola kláves) Klíčenku nepoužívá: pracuje
    /// s uloženými servery uživatele a dotaz macOS na přístup ke Klíčence by
    /// test zablokoval (nově sestavená aplikace ho ještě nemá povolený).
    private var isDisabled: Bool { AppDelegate.isAutomatedRun }

    // Společná část dotazu pro jeden profil.
    private func baseQuery(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: id.uuidString]
    }

    /// Uložené heslo profilu (nil = žádné).
    func secret(for id: UUID) -> String? {
        guard !isDisabled else { return nil }
        var query = baseQuery(id)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Uloží (přepíše) heslo profilu: aktualizace existující položky, jinak nová.
    func setSecret(_ secret: String, for id: UUID) {
        guard !isDisabled else { return }
        let data = Data(secret.utf8)
        let status = SecItemUpdate(baseQuery(id) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        guard status == errSecItemNotFound else { return }
        var query = baseQuery(id)
        query[kSecValueData as String] = data
        query[kSecAttrLabel as String] = service
        SecItemAdd(query as CFDictionary, nil)
    }

    /// Smaže heslo profilu (neexistující položka nevadí).
    func removeSecret(for id: UUID) {
        guard !isDisabled else { return }
        SecItemDelete(baseQuery(id) as CFDictionary)
    }

    /// Zkopíruje uložené heslo na jiný profil (duplikát); bez hesla nic.
    func copySecret(from source: UUID, to target: UUID) {
        if let secret = secret(for: source) {
            setSecret(secret, for: target)
        }
    }

    /// Uloží heslo z formuláře dialogu: při zapnutém ukládání ho zapíše jen při
    /// změně (prázdné smaže), při vypnutém smaže dříve uložené.
    /// - Parameters:
    ///   - secret: heslo z formuláře
    ///   - save: má se heslo ukládat
    ///   - id: profil
    ///   - loaded: heslo naposledy načtené z Klíčenky / zapsané (aktualizuje se)
    ///   - hadStored: měl profil uložené heslo (aktualizuje se)
    func sync(_ secret: String, save: Bool, for id: UUID, loaded: inout String, hadStored: inout Bool) {
        if save {
            if secret != loaded {
                if secret.isEmpty {
                    removeSecret(for: id)
                } else {
                    setSecret(secret, for: id)
                }
                loaded = secret
            }
            hadStored = true
        } else if hadStored {
            removeSecret(for: id)
            loaded = ""
            hadStored = false
        }
    }

    /// Uložená hesla profilů, které heslo ukládají (soubor nastavení s hesly);
    /// profil bez hesla nebo s nedostupnou položkou se přeskočí.
    /// - Parameter profiles: uložená připojení
    /// - Returns: UUID profilu → heslo
    func secrets(of profiles: [SavedConnection]) -> [String: String] {
        var result: [String: String] = [:]
        for profile in profiles where profile.savePassword {
            if let secret = secret(for: profile.id), !secret.isEmpty {
                result[profile.id.uuidString] = secret
            }
        }
        return result
    }

    /// Srovná hesla s novým seznamem profilů (načtení nastavení ze souboru):
    /// odebraný profil a profil, který heslo přestal ukládat, heslo ztratí;
    /// heslo ze souboru se zapíše jen profilu, který heslo ukládá. Profil bez
    /// hesla v souboru si dosavadní heslo ponechá.
    /// - Parameters:
    ///   - old: dosud uložené profily
    ///   - new: nové profily
    ///   - secrets: hesla ze souboru (UUID → heslo)
    func reconcile(old: [SavedConnection], new: [SavedConnection], secrets: [String: String]) {
        let newSaving = Set(new.filter(\.savePassword).map(\.id))
        for profile in old where profile.savePassword && !newSaving.contains(profile.id) {
            removeSecret(for: profile.id)
        }
        for profile in new where profile.savePassword {
            if let secret = secrets[profile.id.uuidString], !secret.isEmpty {
                setSecret(secret, for: profile.id)
            }
        }
    }
}

extension MainWindowController {
    /// Připojí uložený server v panelu (výběr z nabídky disků). Heslo vezme
    /// z Klíčenky, chybějící si vyžádá dialogem.
    func connect(server: ServerProfile, in panel: PanelController) {
        // Klíčenka se čte jen tehdy, když je heslo potřeba (agent, anonymní FTP ne).
        var secret = ""
        if server.needsSecret {
            secret = server.savePassword ? (ServerKeychain.ftp.secret(for: server.id) ?? "") : ""
            if secret.isEmpty {
                guard let entered = askSecret(for: server) else { return }
                secret = entered
            }
        }
        connect(server: server, secret: secret, in: panel)
    }

    /// Připojí server se zadaným heslem: na pozadí s dialogem průběhu,
    /// po úspěchu otevře server v panelu (Odpojit / F12 vrátí předchozí místo).
    func connect(server: ServerProfile, secret: String, in panel: PanelController) {
        // Zrušit zavře dialog hned; síťové volání doběhne na pozadí (max. timeout)
        // a spojení se zahodí.
        var connected: Vfs?
        beginProgress(title: tr("Připojuji k %@…", server.displayName), dismissOnCancel: true, operation: { _ in
            connected = try server.connect(secret: secret)
        }, completion: { [weak self] result in
            guard let self else { return }
            self.endProgress()
            switch result {
            case .success:
                guard let vfs = connected else { return }
                panel.navigate(Location(vfs: vfs, path: "/"), nested: true, focus: panel.currentItem?.name)
                self.activate(panel)
            case .failure(let error):
                self.showConnectError(error, server: server, panel: panel)
            }
        })
    }

    /// Dotaz na heslo (u klíče heslo ke klíči); nil = zrušeno.
    private func askSecret(for server: ServerProfile) -> String? {
        let keyFile = server.effectiveAuth == .keyFile
        return askSecretText(
            title: keyFile ? tr("Heslo ke klíči") : tr("Heslo pro %@", "\(server.user)@\(server.host)"),
            text: keyFile
                ? tr("Klíč %@ je chráněný heslem (server %@).", server.keyPath, server.displayName)
                : tr("Server %@ (%@).", server.displayName, server.urlString),
            okTitle: tr("Připojit"))
    }

    /// Chyba připojení s možností rovnou upravit nastavení serveru.
    private func showConnectError(_ error: Error, server: ServerProfile, panel: PanelController) {
        let response = PromptDialog.show(title: tr("Připojení k %@ se nezdařilo", server.displayName),
                                         message: error.localizedDescription,
                                         buttons: ["OK", tr("Upravit server…")], over: window)
        if response == 1 {
            ConnectWindowController.show(parent: self, panel: panel, selecting: server.id)
        } else {
            focusActivePanel()
        }
    }
}

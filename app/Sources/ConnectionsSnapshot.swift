// SPDX-FileCopyrightText: 2026 Open Samandarin Authors
// SPDX-License-Identifier: GPL-2.0-or-later

// Připojení a nabídka disků v souboru nastavení (Nastavení › Uložit do
// souboru… / Načíst ze souboru…): uložené FTP/SFTP servery, sdílené složky
// sítě Windows a stav nabídky disků. Hesla z Klíčenky se do souboru dostanou
// jen na přání uživatele (při uložení zaškrtávátko v dialogu výběru souboru).

import Foundation

/// Snímek uložených připojení a nabídky disků. V dialogu Nastavení se
/// nezobrazuje, jen prochází souborem a uloží se tlačítkem OK. V souboru
/// sdílí horní úroveň JSON s ostatními volbami (klíče = názvy předvoleb).
struct ConnectionsSnapshot: Equatable {
    /// Uložené FTP/SFTP servery.
    var servers: [ServerProfile] = []
    /// Uložené sdílené složky sítě Windows (SMB).
    var networkShares: [NetworkShare] = []
    /// Pořadí, skrytí, vlastní adresáře a zkratky nabídky disků.
    var places = PlacesState()
    /// Hesla serverů z Klíčenky (UUID profilu → heslo); jen v souboru uloženém s hesly.
    var serverPasswords: [String: String] = [:]
    /// Hesla sdílených složek z Klíčenky (UUID profilu → heslo); jen v souboru uloženém s hesly.
    var networkPasswords: [String: String] = [:]

    // Klíče v souboru (hesla jen v souboru uloženém s hesly).
    private enum CodingKeys: String, CodingKey, CaseIterable {
        case servers, networkShares, placesOrder, hiddenPlaces, customFolders, placeShortcuts
        case serverPasswords, networkPasswords
    }

    init(servers: [ServerProfile] = [], networkShares: [NetworkShare] = [], places: PlacesState = PlacesState()) {
        self.servers = servers
        self.networkShares = networkShares
        self.places = places
    }

    /// Právě uložená připojení a nabídka disků (bez hesel).
    static var current: ConnectionsSnapshot {
        ConnectionsSnapshot(servers: ServerStore.load(), networkShares: NetworkStore.load(), places: PlaceStore.savedState)
    }

    // MARK: Hesla

    /// Má některé připojení heslo uložené v Klíčence (nabídnout uložení hesel)?
    var hasKeychainPasswords: Bool {
        servers.contains { $0.savePassword } || networkShares.contains { $0.savePassword }
    }

    /// Nese snímek hesla (soubor s nimi smí číst jen vlastník)?
    var hasPasswords: Bool {
        !serverPasswords.isEmpty || !networkPasswords.isEmpty
    }

    /// Kopie doplněná o hesla z Klíčenky u profilů, které heslo ukládají
    /// (hesla načtená dříve ze souboru zůstanou, Klíčenka má přednost).
    func withPasswords() -> ConnectionsSnapshot {
        var copy = self
        copy.serverPasswords.merge(ServerKeychain.ftp.secrets(of: servers)) { _, keychain in keychain }
        copy.networkPasswords.merge(ServerKeychain.network.secrets(of: networkShares)) { _, keychain in keychain }
        return copy
    }

    /// Kopie bez hesel.
    func withoutPasswords() -> ConnectionsSnapshot {
        var copy = self
        copy.serverPasswords = [:]
        copy.networkPasswords = [:]
        return copy
    }

    // MARK: Uložení

    /// Uloží snímek jako platná připojení a nabídku disků. Seznamy se zapisují
    /// jen při změně (zápis oznámí změnu nabídce disků); hesla v Klíčence
    /// srovná `ServerKeychain.reconcile`.
    func apply() {
        let old = ConnectionsSnapshot.current
        ServerKeychain.ftp.reconcile(old: old.servers, new: servers, secrets: serverPasswords)
        ServerKeychain.network.reconcile(old: old.networkShares, new: networkShares, secrets: networkPasswords)
        if servers != old.servers {
            ServerStore.save(servers)
        }
        if networkShares != old.networkShares {
            NetworkStore.save(networkShares)
        }
        if places != old.places {
            PlaceStore.restore(places)
        }
    }

    // MARK: Soubor

    /// Načtení ze souboru: nil, když soubor připojení neobsahuje (starší verze –
    /// uložená připojení zůstanou); chybějící seznam je prázdný, zkratky míst
    /// jen přiřaditelné.
    /// - Parameter decoder: dekodér celého souboru nastavení
    init?(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard CodingKeys.allCases.contains(where: container.contains) else { return nil }
        servers = try container.decodeIfPresent([ServerProfile].self, forKey: .servers) ?? []
        networkShares = try container.decodeIfPresent([NetworkShare].self, forKey: .networkShares) ?? []
        places = PlacesState(
            order: try container.decodeIfPresent([String].self, forKey: .placesOrder),
            hidden: try container.decodeIfPresent([String].self, forKey: .hiddenPlaces) ?? [],
            folders: try container.decodeIfPresent([CustomFolder].self, forKey: .customFolders) ?? [],
            shortcuts: try container.decodeIfPresent([String: Int].self, forKey: .placeShortcuts) ?? [:]
        ).sanitized()
        serverPasswords = try container.decodeIfPresent([String: String].self, forKey: .serverPasswords) ?? [:]
        networkPasswords = try container.decodeIfPresent([String: String].self, forKey: .networkPasswords) ?? [:]
    }

    /// Uložení do souboru vedle ostatních voleb; hesla jen, když je snímek nese.
    /// - Parameter encoder: kodér celého souboru nastavení
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(servers, forKey: .servers)
        try container.encode(networkShares, forKey: .networkShares)
        try container.encodeIfPresent(places.order, forKey: .placesOrder)
        try container.encode(places.hidden, forKey: .hiddenPlaces)
        try container.encode(places.folders, forKey: .customFolders)
        try container.encode(places.shortcuts, forKey: .placeShortcuts)
        if !serverPasswords.isEmpty {
            try container.encode(serverPasswords, forKey: .serverPasswords)
        }
        if !networkPasswords.isEmpty {
            try container.encode(networkPasswords, forKey: .networkPasswords)
        }
    }
}

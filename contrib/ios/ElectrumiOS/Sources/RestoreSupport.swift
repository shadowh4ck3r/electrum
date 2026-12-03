import Foundation

/// What the restore screen learned about the text the user typed (see `ios_restore_inspect`).
struct RestoreInfo {
    var kind = "empty"
    var message = ""
    var ok = false
    var suggestBip39 = false
    var canPassphrase = false
    var derivations: [String: String] = [:]

    /// A seed phrase (Electrum or BIP39), as opposed to a key or an address list.
    var isSeedLike: Bool { kind == "electrum_seed" || kind == "bip39" }
}

extension AppModel {
    func inspectRestore(text: String, bip39: Bool) async -> RestoreInfo? {
        guard let r = try? await rpc.call("ios_restore_inspect", ["text": text, "bip39": bip39]) as? [String: Any] else { return nil }
        var info = RestoreInfo()
        info.kind = r["kind"] as? String ?? "empty"
        info.message = r["message"] as? String ?? ""
        info.ok = r["ok"] as? Bool ?? false
        info.suggestBip39 = r["suggest_bip39"] as? Bool ?? false
        info.canPassphrase = r["can_passphrase"] as? Bool ?? false
        info.derivations = r["derivations"] as? [String: String] ?? [:]
        return info
    }

    /// First receiving address for the chosen script type and derivation path (or the reason it is invalid).
    func previewBip39(text: String, passphrase: String, scriptType: String, derivation: String) async -> (address: String?, error: String?) {
        do {
            let r = try await rpc.call("ios_restore_preview", ["text": text, "script_type": scriptType,
                                                                "derivation_path": derivation, "passphrase": passphrase]) as? [String: Any]
            return (r?["address"] as? String, nil)
        } catch { return (nil, error.localizedDescription) }
    }

    /// Seed phrase + Electrum seed extension ("passphrase") or WIF/xprv/addresses, via the stock `restore` command.
    func restoreWallet(name: String, seedOrKeys: String, password: String, passphrase: String?) async throws {
        let path = walletsDir.appendingPathComponent(name).path
        var params: [String: Any] = ["text": seedOrKeys, "wallet_path": path, "password": password, "encrypt_file": true]
        if let passphrase, !passphrase.isEmpty { params["passphrase"] = passphrase }
        _ = try await rpc.call("restore", params)
        try await openWallet(path: path, password: password)
    }

    /// BIP39 seed with an explicit script type and derivation path (BIP44 / BIP49 / BIP84 or any custom path).
    func restoreBip39(name: String, seed: String, passphrase: String, scriptType: String,
                      derivation: String, password: String) async throws {
        let path = walletsDir.appendingPathComponent(name).path
        _ = try await rpc.call("ios_restore_bip39", ["wallet_path": path, "text": seed, "password": password,
                                                     "script_type": scriptType, "derivation_path": derivation,
                                                     "passphrase": passphrase])
        try await openWallet(path: path, password: password)
    }
}

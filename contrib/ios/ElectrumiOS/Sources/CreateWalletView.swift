import SwiftUI

struct CreateWalletView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    enum Mode: String, CaseIterable, Identifiable { case new = "New", restore = "Restore", watch = "Watch-only"; var id: String { rawValue } }
    @State private var mode: Mode = .new
    @State private var name = "default_wallet"
    @State private var seed = ""
    @State private var password = ""
    @State private var error: String?
    @State private var newSeed: String?
    @State private var showScanner = false
    @State private var busy = false
    // Restore options, same as Electrum Desktop: BIP39 seeds, seed extension (passphrase), script type, derivation path.
    @State private var showOptions = false
    @State private var isBip39 = false
    @State private var bip39OptOut = false
    @State private var useExtension = false
    @State private var passphrase = ""
    @State private var scriptType = "p2wpkh"
    @State private var derivation = "m/84'/0'/0'"
    @State private var derivationSet = false
    @State private var info: RestoreInfo?
    @State private var previewAddress: String?
    @State private var previewError: String?

    private var cleanSeed: String { seed.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// BIP39 seed typed in restore mode: show the script type / derivation path step.
    private var bip39Active: Bool { mode == .restore && isBip39 && (info?.isSeedLike ?? false) }

    var body: some View {
        NavigationStack {
            Form {
                Picker("Mode", selection: $mode) { ForEach(Mode.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
                TextField("Wallet file name", text: $name).textInputAutocapitalization(.never).autocorrectionDisabled()
                if mode != .new {
                    Section(header: Text(mode == .watch ? "Master public key" : "Seed or keys"),
                            footer: Text(mode == .watch
                                ? "Paste or scan an xpub / ypub / zpub (or a list of addresses). A watch-only wallet can see balances and build unsigned transactions (PSBT) but can never spend. Sign them on your offline device."
                                : "Seed phrase (Electrum or BIP39), xprv / yprv / zprv, xpub / ypub / zpub, WIF keys (optionally p2pkh:, p2wpkh-p2sh: or p2wpkh: prefixed) or addresses.")) {
                        HStack(alignment: .top) {
                            TextField(mode == .watch ? "xpub… / ypub… / zpub…" : "Seed, xprv/xpub, addresses or WIF keys", text: $seed, axis: .vertical)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                            Button { showScanner = true } label: { Image(systemName: "qrcode.viewfinder").font(.title3) }.buttonStyle(.borderless)
                        }
                    }
                }
                if mode == .restore { restoreOptions }
                SecureField("Password (encrypts the wallet file)", text: $password)
                ErrorText(message: error)
                Button { Task { await go() } } label: {
                    HStack { if busy { ProgressView() }; Text(mode == .new ? "Create" : "Restore").frame(maxWidth: .infinity) }
                }.disabled(busy || name.isEmpty || password.count < 6 || (mode != .new && cleanSeed.isEmpty) || (bip39Active && previewAddress == nil))
            }
            .navigationTitle("Wallet").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .sheet(isPresented: $showScanner) {
                ScannerSheet { code in seed = code.replacingOccurrences(of: "bitcoin:", with: "") }
            }
            .alert("Write down your seed", isPresented: Binding(get: { newSeed != nil }, set: { if !$0 { newSeed = nil; dismiss() } })) {
                Button("I saved it") { newSeed = nil; dismiss() }
            } message: { Text((newSeed ?? "") + "\n\nNever share it. Without it your coins cannot be recovered.") }
            // Hashes instead of the text itself, so the seed is not copied into task identifiers.
            .task(id: "\(mode.rawValue)|\(cleanSeed.hashValue)|\(isBip39)") { await refreshInfo() }
            .task(id: "\(bip39Active)|\(cleanSeed.hashValue)|\(passphrase.hashValue)|\(useExtension)|\(scriptType)|\(derivation)") { await refreshPreview() }
            .onChange(of: scriptType) { newType in
                if let d = info?.derivations[newType] { derivation = d }      // default path for the chosen script type
            }
        }
    }

    // MARK: restore options

    private var bip39Binding: Binding<Bool> {
        Binding(get: { isBip39 }, set: { isBip39 = $0; if !$0 { bip39OptOut = true } })
    }

    @ViewBuilder private var restoreOptions: some View {
        if let info, !cleanSeed.isEmpty {
            Section {
                Label(info.message.isEmpty ? "Not recognized" : info.message,
                      systemImage: info.ok ? "checkmark.seal" : "exclamationmark.triangle")
                    .foregroundStyle(info.ok ? Theme.positive : Theme.warning)
                    .font(.footnote)
            }
        }
        Section(footer: Text("BIP39 seeds come from other wallets and use a different scheme than Electrum seeds. A seed extension (passphrase) is optional: the wrong one opens a different, empty wallet.")) {
            DisclosureGroup("Options", isExpanded: $showOptions) {
                Toggle("BIP39 seed", isOn: bip39Binding)
                Toggle("Extend this seed with custom words (passphrase)", isOn: $useExtension)
                if useExtension {
                    SecureField("Passphrase", text: $passphrase).textInputAutocapitalization(.never).autocorrectionDisabled()
                }
            }
        }
        if bip39Active {
            Section(header: Text("Script type & derivation path"),
                    footer: Text("Compare the first address with the one in your old wallet before restoring. Pick a standard type or edit the path freely, for example m/0' or m/44'/0'/1'. Taproot (BIP86) is not supported by this Electrum version.")) {
                Picker("Script type", selection: $scriptType) {
                    Text("Native SegWit (P2WPKH) · BIP84").tag("p2wpkh")
                    Text("P2SH-SegWit (P2WPKH-P2SH) · BIP49").tag("p2wpkh-p2sh")
                    Text("Legacy (P2PKH) · BIP44").tag("p2pkh")
                }
                TextField("Derivation path", text: $derivation)
                    .font(.system(.body, design: .monospaced))
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                if let a = previewAddress {
                    LabeledContent("First address") { Text(a).font(.system(.footnote, design: .monospaced)).textSelection(.enabled) }
                } else if let e = previewError {
                    Text(e).font(.footnote).foregroundStyle(Theme.negative)
                }
            }
        }
    }

    private func refreshInfo() async {
        guard mode == .restore, !cleanSeed.isEmpty else { info = nil; return }
        try? await Task.sleep(nanoseconds: 300_000_000)
        guard !Task.isCancelled else { return }
        let r = await model.inspectRestore(text: cleanSeed, bip39: isBip39)
        guard !Task.isCancelled else { return }
        info = r
        if !derivationSet, let d = r?.derivations[scriptType] { derivation = d; derivationSet = true }
        if let r, r.suggestBip39, !isBip39, !bip39OptOut { isBip39 = true; showOptions = true }   // not an Electrum seed, but a valid BIP39 one
    }

    private func refreshPreview() async {
        previewAddress = nil; previewError = nil
        guard bip39Active else { return }
        try? await Task.sleep(nanoseconds: 400_000_000)
        guard !Task.isCancelled else { return }
        let r = await model.previewBip39(text: cleanSeed, passphrase: useExtension ? passphrase : "",
                                         scriptType: scriptType, derivation: derivation)
        guard !Task.isCancelled else { return }
        previewAddress = r.address; previewError = r.error
    }

    private func go() async {
        busy = true; error = nil; defer { busy = false }
        do {
            if mode == .new { newSeed = try await model.createWallet(name: name, password: password) }
            else if bip39Active {
                try await model.restoreBip39(name: name, seed: cleanSeed, passphrase: useExtension ? passphrase : "",
                                             scriptType: scriptType, derivation: derivation, password: password)
                dismiss()
            } else {
                let ext = mode == .restore && useExtension && (info?.canPassphrase ?? true) ? passphrase : nil
                try await model.restoreWallet(name: name, seedOrKeys: cleanSeed, password: password, passphrase: ext)
                dismiss()
            }
        } catch { self.error = error.localizedDescription }
    }
}

import SwiftUI
import UniformTypeIdentifiers

/// "More / Tools": wallet menu, desktop-style tools, settings.
struct MoreView: View {
    @EnvironmentObject var model: AppModel
    @State private var showSwitch = false
    @State private var confirmClose = false

    var body: some View {
        NavigationStack {
            List {
                Section("Wallet") {
                    NavigationLink { WalletInfoView() } label: { Label("Wallet information", systemImage: "info.circle") }
                    NavigationLink { ChangePasswordView() } label: { Label("Change password", systemImage: "key") }
                    NavigationLink { ShowSeedView() } label: { Label("Show seed", systemImage: "text.badge.checkmark") }
                    NavigationLink { ExportBackupView() } label: { Label("Export backup", systemImage: "square.and.arrow.up") }
                    NavigationLink { LabelsView() } label: { Label("Labels (import / export)", systemImage: "tag") }
                    Button { showSwitch = true } label: { Label("Switch / create / restore wallet", systemImage: "arrow.left.arrow.right") }
                }
                Section("Tools") {
                    NavigationLink { CoinsView() } label: { Label("Coins (UTXOs)", systemImage: "circle.grid.2x2") }
                    NavigationLink { SignVerifyView() } label: { Label("Sign / verify message", systemImage: "signature") }
                    NavigationLink { EncryptDecryptView() } label: { Label("Encrypt / decrypt message", systemImage: "lock.doc") }
                    NavigationLink { LoadTxView() } label: { Label("Load transaction / PSBT", systemImage: "doc.text.magnifyingglass") }
                    NavigationLink { LightningView() } label: { Label("Lightning channels", systemImage: "bolt") }
                    NavigationLink { ConsoleView() } label: { Label("Console", systemImage: "terminal") }
                }
                Section("App") {
                    NavigationLink { SettingsView() } label: { Label("Settings", systemImage: "gearshape") }
                    NavigationLink { NetworkView() } label: { Label("Network", systemImage: "network") }
                    NavigationLink { AboutView() } label: { Label("About", systemImage: "info.circle.fill") }
                }
                Section {
                    Button("Close wallet", role: .destructive) { confirmClose = true }
                }
            }
            .navigationTitle("More").navigationBarTitleDisplayMode(.inline)
            .confirmationDialog("Close this wallet?", isPresented: $confirmClose, titleVisibility: .visible) {
                Button("Close wallet", role: .destructive) { Task { await model.closeWallet() } }
            }
            .sheet(isPresented: $showSwitch) {
                NavigationStack {
                    WalletPickerContent(onOpened: { showSwitch = false })
                        .navigationTitle("Wallets").navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { showSwitch = false } } }
                }
            }
        }
    }
}

// MARK: - Wallet information

struct WalletInfoView: View {
    @EnvironmentObject var model: AppModel
    @State private var info: [String: Any] = [:]
    @State private var error: String?

    var body: some View {
        List {
            Section("Wallet") {
                kv("Name", info.str("name"))
                kv("Type", info.str("wallet_type"))
                kv("Script type", info.str("script_type"))
                kv("Network", info.str("network"))
                kv("Encrypted", info.bool("storage_encrypted") ? "yes" : "no")
                kv("Watch-only", info.bool("watching_only") ? "yes" : "no")
                kv("Addresses", info.int("num_addresses").map(String.init))
                kv("Gap limit", info.int("gap_limit").map(String.init))
            }
            ForEach(Array(info.arr("keystores").enumerated()), id: \.offset) { i, ks in
                Section("Keystore \(i + 1)") {
                    kv("Type", ks.str("type"))
                    kv("Derivation path", ks.str("derivation"))
                    kv("Master fingerprint", ks.str("fingerprint"))
                    if let x = ks.str("xpub") {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Master public key (xpub)").font(.caption).foregroundStyle(.secondary)
                            Text(x).font(.footnote.monospaced()).textSelection(.enabled)
                            HStack { PillButton(title: "Copy") { Clipboard.copy(x) } }
                        }
                        QRCodeView(text: x).frame(width: 200, height: 200).frame(maxWidth: .infinity)
                    }
                }
            }
            if let id = info.str("lightning_node_id") {
                Section("Lightning") {
                    Text(id).font(.footnote.monospaced()).textSelection(.enabled)
                }
            }
            ErrorText(message: error)
        }
        .navigationTitle("Wallet information").navigationBarTitleDisplayMode(.inline)
        .task { do { info = try await model.callDict("ios_wallet_info") } catch { self.error = error.localizedDescription } }
    }

    @ViewBuilder private func kv(_ k: String, _ v: String?) -> some View {
        if let v, !v.isEmpty {
            HStack(alignment: .top) { Text(k).foregroundStyle(.secondary); Spacer(); Text(v).multilineTextAlignment(.trailing).textSelection(.enabled) }
        }
    }
}

// MARK: - Change password

struct ChangePasswordView: View {
    @EnvironmentObject var model: AppModel
    @State private var old = ""
    @State private var new1 = ""
    @State private var new2 = ""
    @State private var encryptFile = true
    @State private var message: String?
    @State private var isError = false

    var body: some View {
        Form {
            if model.hasPassword { SecureField("Current password", text: $old) }
            SecureField("New password (leave empty to remove)", text: $new1)
            SecureField("Repeat new password", text: $new2)
            Toggle("Encrypt wallet file", isOn: $encryptFile)
            if let message { Text(message).font(.footnote).foregroundStyle(isError ? Theme.negative : Theme.positive) }
            Button("Change password") { Task { await change() } }.disabled(new1 != new2 || (model.hasPassword && old.isEmpty))
        }
        .navigationTitle("Change password").navigationBarTitleDisplayMode(.inline)
    }

    private func change() async {
        do {
            try await model.call("ios_change_password", ["old_password": model.pw(old), "new_password": model.pw(new1), "encrypt_file": encryptFile])
            model.hasPassword = !new1.isEmpty
            message = "Password updated."; isError = false; old = ""; new1 = ""; new2 = ""
        } catch { message = error.localizedDescription; isError = true }
    }
}

// MARK: - Show seed (biometric-gated)

struct ShowSeedView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var security: SecurityManager
    @State private var password = ""
    @State private var seed: String?
    @State private var error: String?

    var body: some View {
        Form {
            Section(footer: Text("Anyone with these words can take all your bitcoin. Never type them into a website or share a screenshot.")) {
                PasswordField(text: $password)
                Button(seed == nil ? "Show seed" : "Hide seed") {
                    if seed != nil { seed = nil } else { Task { await reveal() } }
                }
            }
            if let seed {
                Section("Seed phrase") { Text(seed).font(.body.monospaced()).textSelection(.enabled).privacySensitive() }
            }
            ErrorText(message: error)
        }
        .navigationTitle("Seed").navigationBarTitleDisplayMode(.inline)
        .onDisappear { seed = nil }
    }

    private func reveal() async {
        guard await security.guardAction(required: security.requireForSeed, reason: "Reveal your seed phrase") else {
            error = "Authentication failed."; return
        }
        do { seed = try await model.revealSeed(password: password); error = nil; password = "" }
        catch { self.error = error.localizedDescription }
    }
}

// MARK: - Export backup (copy of the encrypted wallet file -> share sheet)

struct ExportBackupView: View {
    @EnvironmentObject var model: AppModel
    @State private var url: URL?
    @State private var error: String?

    var body: some View {
        Form {
            Section(footer: Text("The backup is an exact copy of the wallet file (still encrypted with your password). Keep it somewhere safe and offline. You also need your seed phrase written on paper.")) {
                Button("Create backup file") { Task { await create() } }
                if let url {
                    ShareLink(item: url) { Label("Share / save “\(url.lastPathComponent)”", systemImage: "square.and.arrow.up") }
                }
            }
            ErrorText(message: error)
        }
        .navigationTitle("Export backup").navigationBarTitleDisplayMode(.inline)
    }

    private func create() async {
        do {
            if let p = try await model.call("ios_export_backup") as? String { url = URL(fileURLWithPath: p) }
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}

// MARK: - Labels import / export (JSON)

struct LabelsView: View {
    @EnvironmentObject var model: AppModel
    @State private var exportURL: URL?
    @State private var importing = false
    @State private var message: String?
    @State private var isError = false

    var body: some View {
        Form {
            Section("Export") {
                Button("Prepare labels.json") { Task { await prepare() } }
                if let exportURL { ShareLink(item: exportURL) { Label("Share labels.json", systemImage: "square.and.arrow.up") } }
            }
            Section("Import") {
                Button("Choose labels file…") { importing = true }
            }
            if let message { Text(message).font(.footnote).foregroundStyle(isError ? Theme.negative : Theme.positive) }
        }
        .navigationTitle("Labels").navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json, .plainText, .item]) { result in
            Task { await importFile(result) }
        }
    }

    private func prepare() async {
        do {
            let json = try await model.call("ios_export_labels") as? String ?? "{}"
            let u = FileManager.default.temporaryDirectory.appendingPathComponent("electrum_labels.json")
            try json.write(to: u, atomically: true, encoding: .utf8)
            exportURL = u; message = nil
        } catch { message = error.localizedDescription; isError = true }
    }

    private func importFile(_ result: Result<URL, Error>) async {
        do {
            let url = try result.get()
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let text = try String(contentsOf: url, encoding: .utf8)
            let n = try await model.call("ios_import_labels", ["data": text]) as? Int ?? 0
            message = "Imported \(n) labels."; isError = false
            await model.refresh()
        } catch { message = error.localizedDescription; isError = true }
    }
}

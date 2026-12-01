import SwiftUI
import UniformTypeIdentifiers

/// Wallet picker content shared by the welcome screen and "Switch wallet" (no NavigationStack of its own).
struct WalletPickerContent: View {
    @EnvironmentObject var model: AppModel
    var onOpened: (() -> Void)? = nil

    @State private var showImporter = false
    @State private var pendingPath: String?
    @State private var needsPassword = false
    @State private var password = ""
    @State private var showCreate = false
    @State private var error: String?
    @State private var localWallets: [String] = []

    var body: some View {
        List {
            Section {
                Button { showImporter = true } label: { Label("Open wallet file…", systemImage: "folder") }
                Button { showCreate = true } label: { Label("Create or restore wallet", systemImage: "plus.circle") }
            }
            if !localWallets.isEmpty {
                Section("Wallets on this device") {
                    ForEach(localWallets, id: \.self) { p in
                        Button {
                            Task { await open(p) }
                        } label: {
                            HStack { Image(systemName: p == model.walletPath ? "checkmark.circle.fill" : "wallet.pass")
                                .foregroundStyle(p == model.walletPath ? Theme.positive : Theme.accent)
                                Text(URL(fileURLWithPath: p).lastPathComponent) }
                        }
                    }
                }
            }
            if let error { Section { Text(error).foregroundStyle(Theme.negative).textSelection(.enabled) } }
        }
        .onAppear { localWallets = model.listLocalWallets() }
        // Desktop Electrum wallet files usually have NO extension (e.g. `default_wallet`), so accept any file.
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.item, .data]) { result in
            switch result {
            case .success(let url):
                do {
                    let p = try model.importWalletFile(url)   // security-scoped access + copy into the sandbox
                    localWallets = model.listLocalWallets()
                    Task { await open(p) }
                } catch { self.error = error.localizedDescription }
            case .failure(let e): error = e.localizedDescription
            }
        }
        .alert("Wallet password", isPresented: $needsPassword) {
            SecureField("Password", text: $password)
            Button("Unlock") { Task { await unlock() } }
            Button("Cancel", role: .cancel) { password = "" }
        }
        .sheet(isPresented: $showCreate, onDismiss: { localWallets = model.listLocalWallets(); if model.walletPath != nil { onOpened?() } }) {
            CreateWalletView()
        }
    }

    private func open(_ path: String) async {
        error = nil; pendingPath = path
        do {
            if try await model.inspectWallet(path: path) { needsPassword = true }
            else { try await model.openWallet(path: path, password: nil); onOpened?() }
        } catch { self.error = error.localizedDescription }
    }

    private func unlock() async {
        guard let path = pendingPath else { return }
        do { try await model.openWallet(path: path, password: password); onOpened?() }
        catch { self.error = error.localizedDescription }
        password = ""
    }
}

struct WelcomeView: View {
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                VStack(spacing: 8) {
                    Image("Logo")
                        .resizable().frame(width: 72, height: 72).clipShape(RoundedRectangle(cornerRadius: 16))
                    Text("Electrum for iOS").font(.title2.bold())
                    Text("iOS Edition by Toolsbrain").font(.footnote).foregroundStyle(.secondary)
                }.padding(.vertical, 16)
                WalletPickerContent()
            }
            .navigationTitle("Electrum").navigationBarTitleDisplayMode(.inline)
        }
    }
}

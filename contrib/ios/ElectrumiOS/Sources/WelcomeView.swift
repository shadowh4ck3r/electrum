import SwiftUI
import UniformTypeIdentifiers

struct WelcomeView: View {
    @EnvironmentObject var model: AppModel
    @State private var showImporter = false
    @State private var pendingPath: String?
    @State private var needsPassword = false
    @State private var password = ""
    @State private var showCreate = false
    @State private var error: String?
    @State private var localWallets: [String] = []

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button { showImporter = true } label: { Label("Open wallet file…", systemImage: "folder") }
                    Button { showCreate = true } label: { Label("Create or restore wallet", systemImage: "plus.circle") }
                }
                if !localWallets.isEmpty {
                    Section("Wallets on this device") {
                        ForEach(localWallets, id: \.self) { p in
                            Button(URL(fileURLWithPath: p).lastPathComponent) { Task { await open(p) } }
                        }
                    }
                }
                if let error { Section { Text(error).foregroundStyle(.red) } }
            }
            .navigationTitle("Electrum")
            .onAppear { localWallets = model.listLocalWallets() }
        }
        // Electrum wallet files usually have no extension, so accept any file.
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.item]) { result in
            switch result {
            case .success(let url):
                do { let p = try model.importWalletFile(url); localWallets = model.listLocalWallets(); Task { await open(p) } }
                catch { self.error = error.localizedDescription }
            case .failure(let e): error = e.localizedDescription
            }
        }
        .alert("Wallet password", isPresented: $needsPassword) {
            SecureField("Password", text: $password)
            Button("Unlock") { Task { await unlock() } }
            Button("Cancel", role: .cancel) { password = "" }
        }
        .sheet(isPresented: $showCreate) { CreateWalletView() }
    }

    private func open(_ path: String) async {
        error = nil; pendingPath = path
        do {
            if try await model.inspectWallet(path: path) { needsPassword = true }
            else { try await model.openWallet(path: path, password: nil) }
        } catch { self.error = error.localizedDescription }
    }

    private func unlock() async {
        guard let path = pendingPath else { return }
        do { try await model.openWallet(path: path, password: password) }
        catch { self.error = error.localizedDescription }
        password = ""
    }
}

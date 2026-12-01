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

    var body: some View {
        NavigationStack {
            Form {
                Picker("Mode", selection: $mode) { ForEach(Mode.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
                TextField("Wallet file name", text: $name).textInputAutocapitalization(.never).autocorrectionDisabled()
                if mode != .new {
                    Section(header: Text(mode == .watch ? "Master public key" : "Seed or keys"),
                            footer: Text(mode == .watch
                                ? "Paste or scan an xpub / ypub / zpub (or a list of addresses). A watch-only wallet can see balances and build unsigned transactions (PSBT) but can never spend. Sign them on your offline device."
                                : "Seed phrase, xprv, WIF keys or addresses.")) {
                        HStack(alignment: .top) {
                            TextField(mode == .watch ? "xpub… / ypub… / zpub…" : "Seed, xprv/xpub, addresses or WIF keys", text: $seed, axis: .vertical)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                            Button { showScanner = true } label: { Image(systemName: "qrcode.viewfinder").font(.title3) }.buttonStyle(.borderless)
                        }
                    }
                }
                SecureField("Password (encrypts the wallet file)", text: $password)
                ErrorText(message: error)
                Button { Task { await go() } } label: {
                    HStack { if busy { ProgressView() }; Text(mode == .new ? "Create" : "Restore").frame(maxWidth: .infinity) }
                }.disabled(busy || name.isEmpty || password.count < 6 || (mode != .new && seed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            }
            .navigationTitle("Wallet").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .sheet(isPresented: $showScanner) {
                ScannerSheet { code in seed = code.replacingOccurrences(of: "bitcoin:", with: "") }
            }
            .alert("Write down your seed", isPresented: Binding(get: { newSeed != nil }, set: { if !$0 { newSeed = nil; dismiss() } })) {
                Button("I saved it") { newSeed = nil; dismiss() }
            } message: { Text((newSeed ?? "") + "\n\nNever share it. Without it your coins cannot be recovered.") }
        }
    }

    private func go() async {
        busy = true; error = nil; defer { busy = false }
        do {
            if mode == .new { newSeed = try await model.createWallet(name: name, password: password) }
            else { try await model.restoreWallet(name: name, seedOrKeys: seed.trimmingCharacters(in: .whitespacesAndNewlines), password: password); dismiss() }
        } catch { self.error = error.localizedDescription }
    }
}

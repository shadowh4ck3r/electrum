import SwiftUI

struct CreateWalletView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var restore = false
    @State private var name = "default_wallet"
    @State private var seed = ""
    @State private var password = ""
    @State private var error: String?
    @State private var newSeed: String?

    var body: some View {
        NavigationStack {
            Form {
                Picker("Mode", selection: $restore) { Text("New").tag(false); Text("Restore").tag(true) }.pickerStyle(.segmented)
                TextField("Wallet file name", text: $name).textInputAutocapitalization(.never).autocorrectionDisabled()
                if restore { TextField("Seed, xprv/xpub, addresses or WIF keys", text: $seed, axis: .vertical).textInputAutocapitalization(.never).autocorrectionDisabled() }
                SecureField("Password (encrypts the wallet file)", text: $password)
                if let error { Text(error).foregroundStyle(.red) }
                Button(restore ? "Restore" : "Create") { Task { await go() } }.disabled(name.isEmpty || password.count < 6)
            }
            .navigationTitle("Wallet")
            .toolbar { Button("Close") { dismiss() } }
            .alert("Write down your seed", isPresented: Binding(get: { newSeed != nil }, set: { if !$0 { newSeed = nil; dismiss() } })) {
                Button("I saved it") { newSeed = nil; dismiss() }
            } message: { Text(newSeed ?? "") }
        }
    }

    private func go() async {
        do {
            if restore { try await model.restoreWallet(name: name, seedOrKeys: seed, password: password); dismiss() }
            else { newSeed = try await model.createWallet(name: name, password: password) }
        } catch { self.error = error.localizedDescription }
    }
}

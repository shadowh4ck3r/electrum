import SwiftUI

/// Wallet picker content shared by the welcome screen and "Switch wallet" (no NavigationStack of its own).
struct WalletPickerContent: View {
    @EnvironmentObject var model: AppModel
    var onOpened: (() -> Void)? = nil

    private enum WalletAlert {
        case password(path: String, hint: String?)
        case failure(String)
    }

    @State private var activeAlert: WalletAlert?
    @State private var password = ""
    @State private var showCreate = false
    @State private var localWallets: [String] = []

    var body: some View {
        List {
            Section {
                Button { pickFile() } label: { Label("Open wallet file…", systemImage: "folder") }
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
        }
        .onAppear { localWallets = model.listLocalWallets() }
        // One alert for both the password prompt and errors (several `.alert`s on one view clash).
        .alert(alertTitle, isPresented: alertBinding, presenting: activeAlert) { alert in
            switch alert {
            case .password(let path, _):
                SecureField("Password", text: $password)
                Button("Unlock") {
                    let pw = password; password = ""
                    Task { await unlock(path: path, password: pw) }
                }
                Button("Cancel", role: .cancel) { password = "" }
            case .failure:
                Button("OK", role: .cancel) {}
            }
        } message: { alert in
            switch alert {
            case .password(_, let hint): if let hint { Text(hint) }
            case .failure(let message): Text(message)
            }
        }
        .sheet(isPresented: $showCreate, onDismiss: { localWallets = model.listLocalWallets(); if model.walletPath != nil { onOpened?() } }) {
            CreateWalletView()
        }
    }

    private var alertTitle: String {
        switch activeAlert {
        case .password: return "Wallet password"
        case .failure: return "Couldn't open wallet"
        case nil: return ""
        }
    }

    private var alertBinding: Binding<Bool> {
        Binding(get: { activeAlert != nil }, set: { if !$0 { activeAlert = nil } })
    }

    // MARK: picking + importing

    private func pickFile() {
        WalletFilePicker.present { result in
            switch result {
            case .success(let url): Task { await importAndOpen(url) }
            case .failure(let e): activeAlert = .failure(e.localizedDescription)
            }
        }
    }

    private func importAndOpen(_ url: URL) async {
        let path: String
        do {
            path = try model.importPickedWallet(url)
            WalletFilePicker.discardTemporaryCopy(url)
        } catch {
            activeAlert = .failure("Could not copy the file into the app: \(error.localizedDescription)")
            return
        }
        localWallets = model.listLocalWallets()
        do {
            let encrypted = try await model.inspectWalletChecked(path: path)
            if encrypted { activeAlert = .password(path: path, hint: nil); return }
        } catch {
            model.discardImportedWallet(path)
            localWallets = model.listLocalWallets()
            activeAlert = .failure(error.localizedDescription)
            return
        }
        await finishOpen(path: path, password: nil)
    }

    // MARK: opening

    private func open(_ path: String) async {
        do {
            if try await model.inspectWalletChecked(path: path) { activeAlert = .password(path: path, hint: nil); return }
        } catch { activeAlert = .failure(error.localizedDescription); return }
        await finishOpen(path: path, password: nil)
    }

    private func unlock(path: String, password: String) async {
        await finishOpen(path: path, password: password)
    }

    private func finishOpen(path: String, password: String?) async {
        do {
            try await model.openWallet(path: path, password: password)
            onOpened?()
        } catch {
            let message = error.localizedDescription
            if password != nil, message.lowercased().contains("password") {
                activeAlert = .password(path: path, hint: "\(message)\nTry again.")
            } else {
                activeAlert = .failure(message)
            }
        }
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

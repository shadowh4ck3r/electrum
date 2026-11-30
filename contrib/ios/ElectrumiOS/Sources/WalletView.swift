import SwiftUI

struct WalletView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        TabView {
            HistoryView().tabItem { Label("History", systemImage: "clock") }
            SendView().tabItem { Label("Send", systemImage: "arrow.up.circle") }
            ReceiveView().tabItem { Label("Receive", systemImage: "arrow.down.circle") }
            AddressesView().tabItem { Label("Addresses", systemImage: "list.bullet") }
            SettingsView().tabItem { Label("Settings", systemImage: "gear") }
        }
        .task { while !Task.isCancelled { await model.refresh(); try? await Task.sleep(nanoseconds: 15_000_000_000) } }
    }
}

struct HistoryView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        NavigationStack {
            List {
                Section("Balance (BTC)") {
                    ForEach(model.balance.sorted(by: { $0.key < $1.key }), id: \.key) { k, v in
                        HStack { Text(k.capitalized); Spacer(); Text(v).monospacedDigit() }
                    }
                }
                Section("Transactions") {
                    ForEach(model.history) { tx in
                        VStack(alignment: .leading) {
                            HStack { Text(tx.date); Spacer()
                                Text(String(format: "%+.8f", Double(tx.amountSat) / 1e8)).monospacedDigit()
                                    .foregroundStyle(tx.amountSat < 0 ? .red : .green) }
                            if !tx.label.isEmpty { Text(tx.label).font(.footnote) }
                            Text("\(tx.confirmations) confirmations").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .refreshable { await model.refresh() }
            .navigationTitle("History")
        }
    }
}

struct SendView: View {
    @EnvironmentObject var model: AppModel
    @State private var address = ""
    @State private var amount = ""
    @State private var feerate = ""
    @State private var password = ""
    @State private var status: String?
    var body: some View {
        NavigationStack {
            Form {
                TextField("Address", text: $address).textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("Amount (BTC, or ! for max)", text: $amount).keyboardType(.numbersAndPunctuation)
                TextField("Fee rate (sat/vB, optional)", text: $feerate).keyboardType(.decimalPad)
                SecureField("Wallet password", text: $password)
                Button("Sign & broadcast") { Task {
                    do { status = "Sent: " + (try await model.send(to: address, amountBTC: amount, feerate: feerate, password: password)) }
                    catch { status = error.localizedDescription }
                } }.disabled(address.isEmpty || amount.isEmpty)
                if let status { Text(status).font(.footnote) }
            }.navigationTitle("Send")
        }
    }
}

struct ReceiveView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                QRCodeView(text: "bitcoin:" + model.receiveAddress).frame(width: 220, height: 220)
                Text(model.receiveAddress).font(.footnote.monospaced()).textSelection(.enabled).padding(.horizontal)
                Button("Copy") { UIPasteboard.general.string = model.receiveAddress }
            }.navigationTitle("Receive")
        }
    }
}

struct AddressesView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        NavigationStack {
            List(model.addresses, id: \.self) { Text($0).font(.footnote.monospaced()).textSelection(.enabled) }
                .navigationTitle("Addresses")
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @State private var password = ""
    @State private var seed: String?
    var body: some View {
        NavigationStack {
            Form {
                Section("Backup") {
                    SecureField("Wallet password", text: $password)
                    Button("Show seed") { Task { seed = try? await model.revealSeed(password: password) } }
                    if let seed { Text(seed).textSelection(.enabled) }
                }
                Button("Close wallet", role: .destructive) { Task { await model.closeWallet() } }
            }.navigationTitle("Settings")
        }
    }
}

import SwiftUI

/// UTXO list. `pickerMode` = coin control inside Send (tap rows to select); otherwise a standalone
/// Coins screen with "Spend selected coins" that jumps to the Send tab.
struct CoinsView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    var pickerMode = false
    @State private var coins: [Coin] = []
    @State private var error: String?
    @State private var loaded = false

    private var spendableTotal: Int { coins.filter { $0.spendable }.reduce(0) { $0 + $1.valueSat } }
    private var selectedTotal: Int { coins.filter { model.selectedCoins.contains($0.outpoint) }.reduce(0) { $0 + $1.valueSat } }

    var body: some View {
        List {
            Section {
                HStack { Text("Coins"); Spacer(); Text("\(coins.count)") }
                HStack { Text("Spendable"); Spacer(); Text(model.amount(spendableTotal, withUnit: true)) }
                if !model.selectedCoins.isEmpty {
                    HStack { Text("Selected (\(model.selectedCoins.count))"); Spacer()
                        Text(model.amount(selectedTotal, withUnit: true)).foregroundStyle(Theme.accent) }
                }
            }
            ErrorText(message: error)
            Section {
                if coins.isEmpty && loaded { Text("No unspent coins.").foregroundStyle(.secondary) }
                ForEach(coins) { c in
                    Button { toggle(c) } label: { CoinRow(coin: c, selected: model.selectedCoins.contains(c.outpoint)) }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .trailing) {
                            Button(c.frozenCoin ? "Unfreeze" : "Freeze") { Task { await freeze(c) } }.tint(.blue)
                        }
                }
            } footer: { Text("Tap to select coins. Swipe to freeze or unfreeze a coin. Frozen coins are never spent automatically.") }
        }
        .navigationTitle(pickerMode ? "Coin control" : "Coins").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .bottomBar) {
                if !model.selectedCoins.isEmpty {
                    Button("Clear") { model.selectedCoins = [] }
                    Spacer()
                    Button(pickerMode ? "Use selected" : "Spend selected coins") {
                        if pickerMode { dismiss() } else { model.selectedTab = .send }
                    }.buttonStyle(.borderedProminent)
                }
            }
        }
        .task { await load() }
        .refreshable { await load() }
    }

    private func toggle(_ c: Coin) {
        guard c.spendable else { error = "This coin is frozen. Unfreeze it first."; return }
        error = nil
        if model.selectedCoins.contains(c.outpoint) { model.selectedCoins.remove(c.outpoint) } else { model.selectedCoins.insert(c.outpoint) }
    }

    private func load() async {
        do {
            coins = try await model.callArray("ios_list_coins").map(Coin.init)
            model.selectedCoins = model.selectedCoins.filter { id in coins.contains { $0.outpoint == id && $0.spendable } }
            error = nil; loaded = true
        } catch { self.error = error.localizedDescription }
    }

    private func freeze(_ c: Coin) async {
        do {
            try await model.call("ios_freeze_coin", ["outpoint": c.outpoint, "freeze": !c.frozenCoin])
            model.selectedCoins.remove(c.outpoint)
            await load()
        } catch { self.error = error.localizedDescription }
    }
}

struct CoinRow: View {
    @EnvironmentObject var model: AppModel
    let coin: Coin
    let selected: Bool
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: selected ? "checkmark.circle.fill" : (coin.spendable ? "circle" : "snowflake"))
                .foregroundStyle(selected ? Theme.accent : (coin.spendable ? Color.secondary : Theme.accent))
            VStack(alignment: .leading, spacing: 2) {
                Text(coin.address).font(.footnote.monospaced()).lineLimit(1).truncationMode(.middle)
                HStack(spacing: 6) {
                    if !coin.label.isEmpty { Text(coin.label).lineLimit(1) }
                    Text(coin.confirmations > 0 ? "\(coin.confirmations.formatted()) conf" : "unconfirmed")
                    if coin.frozenCoin { Text("coin frozen") } else if coin.frozenAddress { Text("address frozen") }
                }.font(.caption).foregroundStyle(.secondary)
                Text(Fmt.short(coin.outpoint, head: 10, tail: 6)).font(.caption2.monospaced()).foregroundStyle(.tertiary)
            }
            Spacer()
            VStack(alignment: .trailing) {
                Text(model.amount(coin.valueSat)).monospacedDigit().font(.subheadline.weight(.semibold))
                if let f = model.fiat(coin.valueSat) { Text(f).font(.caption2).foregroundStyle(.secondary) }
            }
        }.opacity(coin.spendable ? 1 : 0.6)
    }
}

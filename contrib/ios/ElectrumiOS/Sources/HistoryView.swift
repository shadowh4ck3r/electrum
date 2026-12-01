import SwiftUI

struct HistoryView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        NavigationStack {
            List {
                if model.history.isEmpty {
                    Text(model.status.synced ? "No transactions yet." : "Syncing…").foregroundStyle(.secondary)
                }
                ForEach(model.history) { tx in
                    NavigationLink { TransactionDetailView(item: tx) } label: { HistoryRow(tx: tx) }
                }
            }
            .listStyle(.insetGrouped)
            .refreshable { await model.refresh() }
            .navigationTitle("History").navigationBarTitleDisplayMode(.inline)
        }
    }
}

struct HistoryRow: View {
    @EnvironmentObject var model: AppModel
    let tx: HistoryItem

    private var icon: (String, Color) {
        if !tx.isConfirmed { return ("clock.fill", Theme.warning) }
        return tx.incoming ? ("arrow.down.left.circle.fill", Theme.positive) : ("arrow.up.right.circle.fill", Theme.negative)
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon.0).font(.title2).foregroundStyle(icon.1)
            VStack(alignment: .leading, spacing: 2) {
                Text(tx.label.isEmpty ? (tx.incoming ? "Received" : "Sent") : tx.label).lineLimit(1)
                Text(tx.isConfirmed ? tx.dateString : "Unconfirmed").font(.caption).foregroundStyle(.secondary)
                if tx.isConfirmed {
                    Text("\(tx.confirmations.formatted()) confirmations").font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(model.amount(tx.amountSat, signed: true)).monospacedDigit()
                    .foregroundStyle(tx.amountSat < 0 ? Theme.negative : Theme.positive)
                if let f = model.fiat(abs(tx.amountSat)) { Text(f).font(.caption).foregroundStyle(.secondary) }
            }
        }
    }
}

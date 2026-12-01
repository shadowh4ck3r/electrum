import SwiftUI

/// Transaction detail screen: amount, status card (expandable, with neighbouring blocks), details,
/// advanced section (fee rate, size, hex, inputs, outputs) and RBF / CPFP / cancel actions.
struct TransactionDetailView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let item: HistoryItem

    @State private var d: TxDetails?
    @State private var error: String?
    @State private var statusOpen = false
    @State private var advancedOpen = false
    @State private var editingNote = false
    @State private var note = ""
    @State private var replaceKind: ReplaceKind?
    @State private var confirmRemove = false
    @State private var toast: String?

    private var amountSat: Int { d?.amountSat ?? item.amountSat }
    private var title: String { amountSat > 0 ? "Received" : (amountSat < 0 ? "Sent" : "Transfer") }
    private var tint: Color {
        guard let d else { return Color.gray.opacity(0.15) }
        if !d.isConfirmed { return Theme.warning.opacity(0.18) }
        return (d.isIncoming ? Theme.positive : Theme.accent).opacity(0.18)
    }
    private var tintStrong: Color {
        guard let d else { return .gray }
        if !d.isConfirmed { return Theme.warning }
        return d.isIncoming ? Theme.positive : Theme.accent
    }
    private var confText: String {
        guard let d else { return "Loading…" }
        if d.isConfirmed { return d.confirmations >= 6 ? "6+ confirmations" : "\(d.confirmations) confirmation\(d.confirmations == 1 ? "" : "s")" }
        return d.status.isEmpty ? "Unconfirmed" : d.status
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                amountHeader
                statusCard
                if let d { detailsCard(d); advancedCard(d); actions(d) }
                ErrorText(message: error)
                if let toast { Text(toast).font(.footnote).foregroundStyle(Theme.positive) }
            }
            .padding(16)
        }
        .background(Theme.background)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 0) {
                    Text(title).font(.headline)
                    Text(item.isConfirmed ? Fmt.date(d?.timestamp ?? item.timestamp) : "Unconfirmed")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .task { await load() }
        .alert("Note", isPresented: $editingNote) {
            TextField("Description", text: $note)
            Button("Save") { Task { await saveNote() } }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Remove local transaction?", isPresented: $confirmRemove) {
            Button("Remove", role: .destructive) { Task { await removeLocal() } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("This transaction was never broadcast. It will be deleted from the wallet.") }
        .sheet(item: $replaceKind) { kind in
            if let d { ReplaceTxSheet(kind: kind, details: d) { msg in toast = msg; Task { await load(); await model.refresh() } } }
        }
    }

    // MARK: sections
    private var amountHeader: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let f = model.fiat(abs(amountSat)) {
                Text(f).font(.system(size: 40, weight: .bold, design: .rounded)).minimumScaleFactor(0.5).lineLimit(1)
                Text(model.amount(abs(amountSat), withUnit: true)).font(.title3).foregroundStyle(.secondary)
            } else {
                Text(model.amount(abs(amountSat), withUnit: true))
                    .font(.system(size: 34, weight: .bold, design: .rounded)).minimumScaleFactor(0.5).lineLimit(1)
            }
        }.padding(.top, 8)
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button { withAnimation { statusOpen.toggle() } } label: {
                HStack(spacing: 12) {
                    Image(systemName: amountSat >= 0 ? "arrow.down.right" : "arrow.up.right")
                        .font(.headline).frame(width: 40, height: 40)
                        .background(tintStrong.opacity(0.25), in: Circle())
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.headline)
                        Text(confText).font(.subheadline)
                    }
                    Spacer()
                    Image(systemName: statusOpen ? "chevron.up" : "chevron.down")
                }.foregroundStyle(tintStrong)
            }.buttonStyle(.plain)

            if statusOpen, let d {
                Text(statusSentence(d)).font(.subheadline).foregroundStyle(tintStrong)
                if !d.blocks.isEmpty {
                    HStack(spacing: 10) { ForEach(d.blocks) { blockTile($0) } }
                }
            }
        }
        .card(tint: tint)
    }

    private func statusSentence(_ d: TxDetails) -> String {
        let rate = d.feeRate.map { "\($0) sats/vb" } ?? "an unknown fee rate"
        let fee = d.feeSat.map { "\($0.formatted()) sats" } ?? "an unknown fee"
        if d.isConfirmed {
            return "Included in block \(d.height). With a size of \(d.vsize) vb and a fee rate of \(rate), paying \(fee) fee."
        }
        let rbf = d.rbf ? " This transaction signals replace-by-fee (RBF)." : ""
        return "Waiting for a block. Size \(d.vsize) vb, fee rate \(rate), paying \(fee) fee." + rbf
    }

    private func blockTile(_ b: BlockTile) -> some View {
        VStack(alignment: .leading) {
            Text(String(b.height)).font(.subheadline.weight(.semibold))
            Spacer()
            Text(Fmt.time(b.timestamp)).font(.caption)
        }
        .foregroundStyle(tintStrong)
        .padding(10).frame(maxWidth: .infinity, minHeight: 90, alignment: .leading)
        .background(tintStrong.opacity(b.isTxBlock ? 0.12 : 0.28), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(tintStrong, lineWidth: b.isTxBlock ? 2.5 : 0))
    }

    private func row(_ k: String, @ViewBuilder _ v: () -> some View) -> some View {
        HStack { Text(k).foregroundStyle(.secondary); Spacer(); v() }.font(.subheadline)
    }

    private func detailsCard(_ d: TxDetails) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text("Details").font(.headline); Spacer()
                if let u = d.explorerURL, let url = URL(string: u) {
                    Link(destination: url) {
                        Text("explorer").font(.subheadline.weight(.medium)).padding(.horizontal, 12).padding(.vertical, 6)
                            .background(Color(UIColor.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }.padding(.bottom, 12)
            Divider()
            if let fee = d.feeSat {
                row("Network Fee") {
                    Text(feeText(fee)).multilineTextAlignment(.trailing)
                }.padding(.vertical, 12)
                Divider()
            }
            row("ID") {
                Button { Clipboard.copy(d.txid); toast = "Transaction ID copied" } label: {
                    Text(Fmt.short(d.txid, head: 10, tail: 10)).font(.subheadline.monospaced())
                }.buttonStyle(.plain)
            }.padding(.vertical, 12)
            Divider()
            row("Note") {
                if !d.label.isEmpty { Text(d.label).lineLimit(2).multilineTextAlignment(.trailing) }
                PillButton(title: d.label.isEmpty ? "add" : "edit") { note = d.label; editingNote = true }
            }.padding(.top, 12)
        }.card()
    }

    private func feeText(_ fee: Int) -> String {
        let sats = "\(fee.formatted()) sats"
        if let f = model.fiat(fee) { return sats + " / " + f }
        return sats
    }

    private func advancedCard(_ d: TxDetails) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation { advancedOpen.toggle() } } label: {
                HStack { Text("Advanced").font(.headline); Spacer()
                    Image(systemName: advancedOpen ? "chevron.up" : "chevron.down").foregroundStyle(.secondary) }
            }.buttonStyle(.plain)
            if advancedOpen {
                Divider().padding(.vertical, 12)
                row("Fee rate") { Text(d.feeRate.map { "\($0) sats/vb" } ?? "–") }.padding(.bottom, 10)
                row("Size") { Text("\(d.size) B") }.padding(.bottom, 10)
                row("Virtual size") { Text("\(d.vsize) vB") }.padding(.bottom, 10)
                row("RBF") { Text(d.rbf ? "enabled" : "disabled") }.padding(.bottom, 10)
                row("Tx Hex") { PillButton(title: "Copy") { Clipboard.copy(d.hex); toast = "Raw transaction copied" } }
                Divider().padding(.vertical, 12)
                Text("Inputs (\(d.inputs.count))").font(.subheadline).foregroundStyle(.secondary)
                ForEach(d.inputs) { io in ioRow(io, showMine: true) }
                Divider().padding(.vertical, 12)
                Text("Outputs (\(d.outputs.count))").font(.subheadline).foregroundStyle(.secondary)
                ForEach(d.outputs) { io in ioRow(io, showMine: true) }
            }
        }.card()
    }

    private func ioRow(_ io: TxIO, showMine: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(io.address).font(.footnote.monospaced()).textSelection(.enabled)
            HStack(spacing: 8) {
                if let v = io.valueSat { Text(model.amount(v, withUnit: true)).font(.caption).foregroundStyle(.secondary) }
                if showMine && io.isMine { Text(io.isChange ? "change" : "mine").font(.caption2)
                    .padding(.horizontal, 6).padding(.vertical, 1).background(Theme.accent.opacity(0.2), in: Capsule()) }
            }
        }.padding(.vertical, 4)
    }

    @ViewBuilder private func actions(_ d: TxDetails) -> some View {
        if d.canBump || d.canCpfp || d.canCancel || d.canRemove {
            VStack(spacing: 10) {
                if d.canBump { actionButton("Bump fee (RBF)", "arrow.up.forward.circle") { replaceKind = .bump } }
                if d.canCpfp { actionButton("Child pays for parent (CPFP)", "arrow.triangle.merge") { replaceKind = .cpfp } }
                if d.canCancel { actionButton("Cancel transaction", "xmark.circle", role: .destructive) { replaceKind = .cancel } }
                if d.canRemove { actionButton("Remove local transaction", "trash", role: .destructive) { confirmRemove = true } }
            }
        }
    }

    private func actionButton(_ t: String, _ icon: String, role: ButtonRole? = nil, _ action: @escaping () -> Void) -> some View {
        Button(role: role, action: action) {
            Label(t, systemImage: icon).frame(maxWidth: .infinity).padding(.vertical, 12)
        }.buttonStyle(.bordered)
    }

    // MARK: logic
    private func load() async {
        do { d = TxDetails(try await model.callDict("ios_tx_details", ["txid": item.id])); error = nil }
        catch { self.error = error.localizedDescription }
    }

    private func saveNote() async {
        do {
            try await model.call("ios_set_label", ["key": item.id, "label": note])
            await load(); await model.refresh()
        } catch { self.error = error.localizedDescription }
    }

    private func removeLocal() async {
        do { try await model.call("ios_remove_local_tx", ["txid": item.id]); await model.refresh(); dismiss() }
        catch { self.error = error.localizedDescription }
    }
}

// MARK: - RBF bump / CPFP / cancel sheet

enum ReplaceKind: String, Identifiable {
    case bump, cpfp, cancel
    var id: String { rawValue }
}

struct ReplaceTxSheet: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var security: SecurityManager
    @Environment(\.dismiss) private var dismiss
    let kind: ReplaceKind
    let details: TxDetails
    var onDone: (String) -> Void

    @State private var rate = ""
    @State private var decreasePayment = false
    @State private var password = ""
    @State private var busy = false
    @State private var error: String?
    @State private var cpfp: [String: Any] = [:]

    private var title: String {
        switch kind { case .bump: return "Bump fee"; case .cpfp: return "Child pays for parent"; case .cancel: return "Cancel transaction" }
    }
    private var rateLabel: String { kind == .cpfp ? "Target package fee rate (sat/vB)" : "New fee rate (sat/vB)" }
    private var currentRate: Double { Double(details.feeRate ?? "") ?? 1 }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    switch kind {
                    case .bump:
                        Text("Replaces this unconfirmed transaction with one that pays a higher fee rate (BIP-125). Current rate: \(details.feeRate ?? "?") sat/vB.")
                    case .cpfp:
                        Text("Spends an output of this transaction in a new child transaction that pays enough fee for both to confirm. Parent rate: \(cpfp.str("parent_fee_rate") ?? details.feeRate ?? "?") sat/vB.")
                    case .cancel:
                        Text("Double-spends the inputs back to your own wallet with a higher fee so the original payment never confirms. Only works if the receiver has not been paid yet and the tx signals RBF.")
                    }
                }.font(.footnote)
                Section(rateLabel) {
                    TextField("sat/vB", text: $rate).keyboardType(.decimalPad)
                    if !model.feeOptions.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack { ForEach(model.feeOptions) { o in
                                Button("\(o.satPerVb, specifier: "%.1f") · \(o.etaText)") { rate = String(format: "%.1f", max(o.satPerVb, currentRate + 1)) }
                                    .buttonStyle(.bordered).font(.caption)
                            } }
                        }
                    }
                }
                if kind == .bump {
                    Section(footer: Text("Off: the extra fee comes from your change / other coins. On: the recipient receives less.")) {
                        Toggle("Pay extra fee from the payment amount", isOn: $decreasePayment)
                    }
                }
                Section { PasswordField(text: $password) }
                if let error { Section { ErrorText(message: error) } }
                Section {
                    Button { Task { await submit() } } label: {
                        HStack { if busy { ProgressView() }; Text("Sign & broadcast").frame(maxWidth: .infinity) }
                    }.disabled(busy || Double(rate) == nil || (Double(rate) ?? 0) <= 0)
                }
            }
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .task {
                rate = String(format: "%.1f", max(currentRate + 1, model.feeOptions.first?.satPerVb ?? 0, 2))
                if kind == .cpfp { cpfp = (try? await model.callDict("ios_cpfp_info", ["txid": details.txid])) ?? [:] }
            }
        }
    }

    private func submit() async {
        guard await security.guardAction(required: security.requireForBroadcast, reason: "Authorize this transaction") else {
            error = "Authentication failed."; return
        }
        busy = true; error = nil; defer { busy = false }
        var p: [String: Any] = ["txid": details.txid, "password": model.pw(password), "broadcast": true]
        let method: String
        switch kind {
        case .bump: method = "ios_bump_fee"; p["new_fee_rate"] = rate; p["decrease_payment"] = decreasePayment
        case .cpfp: method = "ios_cpfp"; p["target_fee_rate"] = rate
        case .cancel: method = "ios_cancel_tx"; p["new_fee_rate"] = rate
        }
        do {
            let r = try await model.callDict(method, p)
            onDone("Broadcast: " + Fmt.short(r.str("txid") ?? "", head: 8, tail: 8))
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

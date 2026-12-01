import SwiftUI

struct SendView: View {
    @EnvironmentObject var model: AppModel
    @State private var address = ""
    @State private var amount = ""
    @State private var useMax = false
    @State private var note = ""
    @State private var rbf = true
    @State private var preset: FeePreset = .medium
    @State private var customFee = ""
    @State private var showScanner = false
    @State private var previewBox: PreviewBox?
    @State private var password = ""
    @State private var busy = false
    @State private var error: String?
    @State private var sentTxid: String?

    private var feeOptions: [FeeOption] { model.feeOptions }

    /// Live estimates -> three mobile presets. Falls back to nil while estimates are not available.
    private func rate(for p: FeePreset) -> Double? {
        guard !feeOptions.isEmpty else { return nil }
        func closest(_ blocks: Int) -> Double? { feeOptions.min { abs($0.blocks - blocks) < abs($1.blocks - blocks) }?.satPerVb }
        switch p {
        case .fast: return closest(1)
        case .medium: return closest(3)          // ~30 minutes
        case .economy: return feeOptions.map(\.satPerVb).min()
        case .custom: return Double(customFee)
        }
    }
    private var feeRateString: String {
        let r = rate(for: preset) ?? Double(customFee) ?? 1
        return String(format: "%.1f", max(r, 1))
    }
    /// Rough fee for a typical 1-in / 2-out native segwit payment (~141 vB), shown before review.
    private var estimatedFeeText: String {
        let sat = Int((Double(feeRateString) ?? 1) * 141)
        return "≈ \(sat.formatted()) sat" + (model.fiat(sat).map { " (\($0))" } ?? "")
    }
    private var amountSat: Int? { Fmt.parseAmount(amount, unit: model.unit) }
    private var canPreview: Bool {
        PaymentURI.looksLikeAddress(address.trimmingCharacters(in: .whitespaces)) &&
        (useMax || (amountSat ?? 0) > 0) && (preset != .custom || Double(customFee) != nil) && !busy
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Pay to") {
                    HStack {
                        TextField("Bitcoin address or bitcoin: URI", text: $address, axis: .vertical)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .onChange(of: address) { v in if v.lowercased().hasPrefix("bitcoin:") { apply(PaymentURI.parse(v)) } }
                        Button { showScanner = true } label: { Image(systemName: "qrcode.viewfinder").font(.title3) }
                            .buttonStyle(.borderless)
                        Button { apply(PaymentURI.parse(Clipboard.paste())) } label: { Image(systemName: "doc.on.clipboard") }
                            .buttonStyle(.borderless)
                    }
                    HStack {
                        if useMax { Text("Max (all spendable)").foregroundStyle(.secondary); Spacer() }
                        else { AmountFields(amountText: $amount) }
                        Button(useMax ? "Edit" : "Max") { useMax.toggle(); if useMax { amount = "" } }.buttonStyle(.borderless)
                    }
                    TextField("Description (optional)", text: $note)
                }

                Section(header: Text("Fee"), footer: Text("Rates come from live Electrum server estimates. \(estimatedFeeText) for a typical payment.")) {
                    ForEach(FeePreset.allCases) { p in
                        Button { preset = p } label: {
                            HStack {
                                Image(systemName: preset == p ? "largecircle.fill.circle" : "circle").foregroundStyle(Theme.accent)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(p.title)
                                    Text(p.subtitle).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if p != .custom, let r = rate(for: p) { Text("\(r, specifier: "%.1f") sat/vB").font(.subheadline.monospacedDigit()) }
                            }
                        }.buttonStyle(.plain)
                    }
                    if preset == .custom {
                        HStack { TextField("sat/vB", text: $customFee).keyboardType(.decimalPad); Text("sat/vB").foregroundStyle(.secondary) }
                    }
                    Toggle("Replace-by-fee (RBF)", isOn: $rbf)
                    NavigationLink {
                        CoinsView(pickerMode: true)
                    } label: {
                        HStack { Text("Coin control"); Spacer()
                            Text(model.selectedCoins.isEmpty ? "Automatic" : "\(model.selectedCoins.count) selected").foregroundStyle(.secondary) }
                    }
                }

                Section {
                    Button { Task { await makePreview() } } label: {
                        HStack { if busy { ProgressView() }; Text("Review payment").frame(maxWidth: .infinity) }
                    }.disabled(!canPreview)
                    ErrorText(message: error)
                    if let sentTxid {
                        Text("Sent: \(Fmt.short(sentTxid, head: 12, tail: 12))").font(.footnote).foregroundStyle(Theme.positive)
                    }
                }
            }
            .navigationTitle("Send").navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showScanner) { ScannerSheet { apply(PaymentURI.parse($0) ?? PaymentURI(address: $0)) } }
            .sheet(item: $previewBox) { box in
                ConfirmSendSheet(preview: box.p, note: note, password: $password) { txid in
                    sentTxid = txid; previewBox = nil; address = ""; amount = ""; note = ""; password = ""; useMax = false
                }
            }
            .onAppear { applyPending() }
            .onChange(of: model.pendingPayment) { _ in applyPending() }
            .task { if model.feeOptions.isEmpty { await model.loadFeeOptions() } }
        }
    }

    private func apply(_ uri: PaymentURI?) {
        guard let uri else { error = "Not a Bitcoin address or payment URI."; return }
        error = nil
        address = uri.address
        if let a = uri.amountBTC, let sat = Fmt.parseAmount(a, unit: "BTC") {
            amount = Fmt.amount(sat, unit: model.unit).replacingOccurrences(of: ",", with: ""); useMax = false
        }
        if let l = uri.message ?? uri.label, !l.isEmpty { note = l }
    }

    private func applyPending() {
        if let p = model.pendingPayment { apply(p); model.pendingPayment = nil }
    }

    private func makePreview() async {
        busy = true; error = nil; defer { busy = false }
        do {
            let p = try await model.previewSend(to: address.trimmingCharacters(in: .whitespaces),
                                                amountSat: amountSat, max: useMax, feeRate: feeRateString, rbf: rbf)
            previewBox = PreviewBox(p: p)
        } catch { self.error = error.localizedDescription }
    }
}

struct PreviewBox: Identifiable { let id = UUID(); let p: TxPreview }

struct ConfirmSendSheet: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var security: SecurityManager
    @Environment(\.dismiss) private var dismiss
    let preview: TxPreview
    let note: String
    @Binding var password: String
    var onSent: (String) -> Void
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Outputs") {
                    ForEach(preview.outputs) { o in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(o.address).font(.footnote.monospaced())
                            HStack {
                                Text(model.amount(o.valueSat ?? 0, withUnit: true)).font(.subheadline.weight(.semibold))
                                if let f = model.fiat(o.valueSat ?? 0) { Text(f).font(.caption).foregroundStyle(.secondary) }
                                if o.isMine { Text(o.isChange ? "change" : "mine").font(.caption2)
                                    .padding(.horizontal, 6).background(Theme.accent.opacity(0.2), in: Capsule()) }
                            }
                        }
                    }
                }
                Section("Fee") {
                    HStack { Text("Fee"); Spacer(); Text("\(preview.feeSat.formatted()) sat" + (model.fiat(preview.feeSat).map { " / \($0)" } ?? "")) }
                    HStack { Text("Rate"); Spacer(); Text("\(preview.feeRate) sat/vB · \(preview.vsize) vB") }
                    HStack { Text("RBF"); Spacer(); Text(preview.rbf ? "on" : "off") }
                }
                if model.status.watchingOnly {
                    Section(header: Text("Watch-only wallet"), footer: Text("This wallet cannot sign. Export the unsigned PSBT, sign it on your offline / hardware device, then load the signed result under More → Load transaction.")) {
                        NavigationLink("Show PSBT as QR code") { PSBTQRView(psbt: preview.psbt) }
                        PillButton(title: "Copy PSBT (base64)") { Clipboard.copy(preview.psbt) }
                        ShareLink(item: preview.psbt) { Label("Share PSBT", systemImage: "square.and.arrow.up") }
                    }
                } else {
                    Section { PasswordField(text: $password); ErrorText(message: error) }
                    Section {
                        Button { Task { await send() } } label: {
                            HStack { if busy { ProgressView() }; Text("Sign & broadcast").frame(maxWidth: .infinity) }
                        }.disabled(busy || (model.hasPassword && password.isEmpty))
                    }
                }
            }
            .navigationTitle("Confirm").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Back") { dismiss() } } }
        }
    }

    private func send() async {
        guard await security.guardAction(required: security.requireForBroadcast, reason: "Authorize this payment") else {
            error = "Authentication failed."; return
        }
        busy = true; error = nil; defer { busy = false }
        do { onSent(try await model.signAndBroadcast(psbt: preview.psbt, password: password, label: note)) }
        catch { self.error = error.localizedDescription }
    }
}

enum FeePreset: String, CaseIterable, Identifiable {
    case fast, medium, economy, custom
    var id: String { rawValue }
    var title: String {
        switch self { case .fast: return "Next block / Fast"; case .medium: return "~30 mins / Medium"; case .economy: return "Economy"; case .custom: return "Custom" }
    }
    var subtitle: String {
        switch self { case .fast: return "Usually the next block (~10 min)"; case .medium: return "Usually within ~30 minutes"
        case .economy: return "Lowest estimate, may take hours"; case .custom: return "Set your own sat/vB" }
    }
}

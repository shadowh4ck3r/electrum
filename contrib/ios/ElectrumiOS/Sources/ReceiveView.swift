import SwiftUI

struct ReceiveView: View {
    @EnvironmentObject var model: AppModel
    @State private var memo = ""
    @State private var amount = ""
    @State private var expiryLabel = "1 hour"
    @State private var requests: [PaymentRequest] = []
    @State private var error: String?
    @State private var shown: PaymentRequest?
    @State private var busy = false

    private static let expiries: [(String, Int)] = [("10 mins", 600), ("1 hour", 3600), ("1 day", 86400), ("1 week", 604800), ("Never", 0)]
    private var expirySeconds: Int { Self.expiries.first { $0.0 == expiryLabel }?.1 ?? 3600 }
    private var amountSat: Int? { amount.isEmpty ? nil : Fmt.parseAmount(amount, unit: model.unit) }
    /// QR content updates live with the description / amount; the request is only stored on "Save request".
    private var uri: String {
        PaymentURI.build(address: model.receiveAddress, amountSat: amountSat, message: memo)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 10) {
                        if model.receiveAddress.isEmpty { ProgressView().frame(height: 220) }
                        else {
                            QRCodeView(text: uri).frame(width: 220, height: 220)
                            Text(model.receiveAddress).font(.footnote.monospaced()).multilineTextAlignment(.center).textSelection(.enabled)
                            HStack(spacing: 12) {
                                PillButton(title: "Copy address") { Clipboard.copy(model.receiveAddress) }
                                PillButton(title: "Copy URI") { Clipboard.copy(uri) }
                                ShareLink(item: uri) { Text("Share").font(.subheadline.weight(.medium)).padding(.horizontal, 12).padding(.vertical, 6)
                                    .background(Color(UIColor.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8)) }
                            }
                        }
                    }.frame(maxWidth: .infinity)
                }
                Section("Payment request") {
                    TextField("Description", text: $memo)
                    AmountFields(amountText: $amount, placeholder: "Requested amount")
                    Picker("Expires", selection: $expiryLabel) { ForEach(Self.expiries, id: \.0) { Text($0.0).tag($0.0) } }
                    Button { Task { await save() } } label: {
                        HStack { if busy { ProgressView() }; Text("Save request").frame(maxWidth: .infinity) }
                    }.disabled(busy || model.receiveAddress.isEmpty || (!amount.isEmpty && amountSat == nil))
                    ErrorText(message: error)
                }
                if !requests.isEmpty {
                    Section("Saved requests") {
                        ForEach(requests) { r in
                            Button { shown = r } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack { Text(r.message.isEmpty ? "(no description)" : r.message).lineLimit(1); Spacer()
                                        Text(r.amountSat > 0 ? model.amount(r.amountSat, withUnit: true) : "any amount").font(.subheadline) }
                                    Text("\(Fmt.short(r.address, head: 12, tail: 8)) · \(r.statusStr)").font(.caption).foregroundStyle(.secondary)
                                }
                            }.buttonStyle(.plain)
                        }.onDelete { idx in Task { await delete(idx) } }
                    }
                }
            }
            .navigationTitle("Receive").navigationBarTitleDisplayMode(.inline)
            .sheet(item: $shown) { r in RequestDetailSheet(request: r) }
            .task { await loadRequests() }
            .refreshable { await model.refresh(); await loadRequests() }
        }
    }

    private func loadRequests() async {
        requests = ((try? await model.callArray("ios_list_requests")) ?? []).map(PaymentRequest.init)
    }

    private func save() async {
        busy = true; error = nil; defer { busy = false }
        do {
            let r = try await model.callDict("ios_create_request",
                                             ["amount_sat": amountSat ?? 0, "memo": memo, "expiry": expirySeconds])
            shown = PaymentRequest(r)
            memo = ""; amount = ""
            await model.refresh(); await loadRequests()
        } catch { self.error = error.localizedDescription }
    }

    private func delete(_ idx: IndexSet) async {
        for i in idx {
            _ = try? await model.call("ios_delete_request", ["request_id": requests[i].id])
        }
        await model.refresh(); await loadRequests()
    }
}

struct RequestDetailSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let request: PaymentRequest
    private var uri: String { request.uri.isEmpty ? PaymentURI.build(address: request.address, amountSat: request.amountSat, message: request.message) : request.uri }

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                QRCodeView(text: uri).frame(width: 240, height: 240)
                Text(request.address).font(.footnote.monospaced()).textSelection(.enabled).multilineTextAlignment(.center)
                if request.amountSat > 0 { Text(model.amount(request.amountSat, withUnit: true)).font(.title3.weight(.semibold)) }
                if !request.message.isEmpty { Text(request.message).foregroundStyle(.secondary) }
                Text(request.expiry == 0 ? "Never expires" : "Status: \(request.statusStr)").font(.caption).foregroundStyle(.secondary)
                HStack { PillButton(title: "Copy URI") { Clipboard.copy(uri) }; ShareLink(item: uri) { Text("Share") } }
                Spacer()
            }
            .padding()
            .navigationTitle("Request").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

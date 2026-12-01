import SwiftUI

struct AddressesView: View {
    @EnvironmentObject var model: AppModel
    enum Kind: String, CaseIterable, Identifiable { case receiving = "Receiving", change = "Change"; var id: String { rawValue } }
    enum Filter: String, CaseIterable, Identifiable { case all = "All", funded = "Funded", unused = "Unused"; var id: String { rawValue } }

    @State private var kind: Kind = .receiving
    @State private var filter: Filter = .all
    @State private var items: [AddressItem] = []
    @State private var selected: AddressItem?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Type", selection: $kind) { ForEach(Kind.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
                    Picker("Show", selection: $filter) { ForEach(Filter.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
                }
                ErrorText(message: error)
                Section("\(items.count) addresses") {
                    ForEach(items) { a in
                        Button { selected = a } label: { AddressRow(item: a) }.buttonStyle(.plain)
                            .swipeActions(edge: .trailing) {
                                Button(a.frozen ? "Unfreeze" : "Freeze") { Task { await toggleFreeze(a) } }.tint(.blue)
                            }
                            .contextMenu {
                                Button("Copy address") { Clipboard.copy(a.address) }
                                Button(a.frozen ? "Unfreeze" : "Freeze") { Task { await toggleFreeze(a) } }
                            }
                    }
                }
            }
            .navigationTitle("Addresses").navigationBarTitleDisplayMode(.inline)
            .task(id: "\(kind.rawValue)-\(filter.rawValue)") { await load() }
            .refreshable { await load() }
            .sheet(item: $selected, onDismiss: { Task { await load() } }) { AddressDetailSheet(item: $0) }
        }
    }

    private func load() async {
        do {
            items = try await model.callArray("ios_addresses", ["kind": kind == .receiving ? "receiving" : "change",
                                                                 "filter": filter.rawValue.lowercased()]).map(AddressItem.init)
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func toggleFreeze(_ a: AddressItem) async {
        do { try await model.call("ios_freeze_address", ["address": a.address, "freeze": !a.frozen]); await load() }
        catch { self.error = error.localizedDescription }
    }
}

struct AddressRow: View {
    @EnvironmentObject var model: AppModel
    let item: AddressItem
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(item.address).font(.footnote.monospaced()).lineLimit(1).truncationMode(.middle)
            HStack(spacing: 8) {
                if !item.label.isEmpty { Text(item.label).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                Spacer()
                if item.frozen { Label("frozen", systemImage: "snowflake").font(.caption2).foregroundStyle(Theme.accent) }
                if item.used && item.balanceSat == 0 { Text("used").font(.caption2).foregroundStyle(.secondary) }
                if item.balanceSat > 0 { Text(model.amount(item.balanceSat, withUnit: true)).font(.caption.weight(.semibold)) }
            }
        }
    }
}

struct AddressDetailSheet: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var security: SecurityManager
    @Environment(\.dismiss) private var dismiss
    @State var item: AddressItem
    @State private var label = ""
    @State private var password = ""
    @State private var privateKey: String?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 10) {
                        QRCodeView(text: "bitcoin:" + item.address).frame(width: 200, height: 200)
                        Text(item.address).font(.footnote.monospaced()).textSelection(.enabled).multilineTextAlignment(.center)
                    }.frame(maxWidth: .infinity)
                }
                Section("Label") {
                    TextField("Label", text: $label)
                    Button("Save label") { Task {
                        do { try await model.call("ios_set_label", ["key": item.address, "label": label]); item.label = label }
                        catch { self.error = error.localizedDescription } } }
                }
                Section("Info") {
                    HStack { Text("Balance"); Spacer(); Text(model.amount(item.balanceSat, withUnit: true)) }
                    HStack { Text("Transactions"); Spacer(); Text("\(item.txCount)") }
                    Toggle("Frozen (exclude from spending)", isOn: Binding(get: { item.frozen }, set: { v in
                        Task { do { try await model.call("ios_freeze_address", ["address": item.address, "freeze": v]); item.frozen = v }
                               catch { self.error = error.localizedDescription } } }))
                }
                Section("Private key") {
                    PasswordField(text: $password)
                    if let privateKey { Text(privateKey).font(.footnote.monospaced()).textSelection(.enabled).privacySensitive() }
                    Button(privateKey == nil ? "Show private key" : "Hide") {
                        if privateKey != nil { privateKey = nil } else { Task { await reveal() } }
                    }
                }
                ErrorText(message: error)
            }
            .navigationTitle("Address").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .onAppear { label = item.label }
        }
    }

    private func reveal() async {
        guard await security.guardAction(required: security.requireForKeys, reason: "Export private key") else {
            error = "Authentication failed."; return
        }
        do {
            privateKey = try await model.call("ios_private_key", ["address": item.address, "password": model.pw(password)]) as? String
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}

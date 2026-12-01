import SwiftUI

// MARK: - Sign / verify message

struct SignVerifyView: View {
    @EnvironmentObject var model: AppModel
    @State private var mode = 0
    @State private var address = ""
    @State private var message = ""
    @State private var signature = ""
    @State private var password = ""
    @State private var result: String?
    @State private var ok: Bool?
    @State private var error: String?

    var body: some View {
        Form {
            Picker("Mode", selection: $mode) { Text("Sign").tag(0); Text("Verify").tag(1) }.pickerStyle(.segmented)
            Section("Address") {
                TextField("Bitcoin address", text: $address).textInputAutocapitalization(.never).autocorrectionDisabled()
                if mode == 0 { Button("Use my current receiving address") { address = model.receiveAddress } }
            }
            Section("Message") { TextField("Message", text: $message, axis: .vertical).lineLimit(3...8) }
            if mode == 0 {
                Section { PasswordField(text: $password) }
                Button("Sign message") { Task { await sign() } }.disabled(address.isEmpty || message.isEmpty)
                if let result { Section("Signature") {
                    Text(result).font(.footnote.monospaced()).textSelection(.enabled)
                    PillButton(title: "Copy") { Clipboard.copy(result) } } }
            } else {
                Section("Signature (base64)") { TextField("Signature", text: $signature, axis: .vertical).lineLimit(2...5)
                    .textInputAutocapitalization(.never).autocorrectionDisabled() }
                Button("Verify signature") { Task { await verify() } }.disabled(address.isEmpty || message.isEmpty || signature.isEmpty)
                if let ok { Label(ok ? "Signature is valid" : "Signature is NOT valid", systemImage: ok ? "checkmark.seal.fill" : "xmark.seal.fill")
                    .foregroundStyle(ok ? Theme.positive : Theme.negative) }
            }
            ErrorText(message: error)
        }
        .navigationTitle("Sign / verify").navigationBarTitleDisplayMode(.inline)
    }

    private func sign() async {
        do { result = try await model.call("ios_sign_message", ["address": address, "message": message, "password": model.pw(password)]) as? String; error = nil }
        catch { self.error = error.localizedDescription }
    }
    private func verify() async {
        do { ok = try await model.call("ios_verify_message", ["address": address, "signature": signature, "message": message]) as? Bool; error = nil }
        catch { self.error = error.localizedDescription }
    }
}

// MARK: - Encrypt / decrypt message

struct EncryptDecryptView: View {
    @EnvironmentObject var model: AppModel
    @State private var mode = 0
    @State private var pubkey = ""
    @State private var address = ""
    @State private var message = ""
    @State private var password = ""
    @State private var output: String?
    @State private var error: String?

    var body: some View {
        Form {
            Picker("Mode", selection: $mode) { Text("Encrypt").tag(0); Text("Decrypt").tag(1) }.pickerStyle(.segmented)
            Section(header: Text("Public key"), footer: Text(mode == 0 ? "Encrypts so only the owner of this key can read it." : "Public key of one of YOUR wallet addresses.")) {
                TextField("Public key (hex)", text: $pubkey, axis: .vertical).textInputAutocapitalization(.never).autocorrectionDisabled()
                HStack {
                    TextField("…or wallet address", text: $address).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("Get key") { Task { await fillKey() } }.buttonStyle(.borderless).disabled(address.isEmpty)
                }
            }
            Section(mode == 0 ? "Message" : "Encrypted message") { TextField(mode == 0 ? "Message" : "Encrypted (base64)", text: $message, axis: .vertical).lineLimit(3...8) }
            if mode == 1 { Section { PasswordField(text: $password) } }
            Button(mode == 0 ? "Encrypt" : "Decrypt") { Task { await run() } }.disabled(pubkey.isEmpty || message.isEmpty)
            if let output { Section("Result") { Text(output).font(.footnote.monospaced()).textSelection(.enabled); PillButton(title: "Copy") { Clipboard.copy(output) } } }
            ErrorText(message: error)
        }
        .navigationTitle("Encrypt / decrypt").navigationBarTitleDisplayMode(.inline)
    }

    private func fillKey() async {
        do { pubkey = try await model.call("ios_pubkey_for_address", ["address": address]) as? String ?? ""; error = nil }
        catch { self.error = error.localizedDescription }
    }
    private func run() async {
        do {
            if mode == 0 { output = try await model.call("ios_encrypt_message", ["pubkey": pubkey, "message": message]) as? String }
            else { output = try await model.call("ios_decrypt_message", ["pubkey": pubkey, "message": message, "password": model.pw(password)]) as? String }
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}

// MARK: - Load raw transaction / PSBT (paste or scan), sign, broadcast

struct LoadTxView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var security: SecurityManager
    @State private var raw = ""
    @State private var decoded: [String: Any]?
    @State private var showScanner = false
    @State private var password = ""
    @State private var busy = false
    @State private var message: String?
    @State private var error: String?

    var body: some View {
        Form {
            Section(header: Text("Raw transaction or PSBT"), footer: Text("Accepts hex, base64 and base43 (the format used in Electrum QR codes).")) {
                TextEditor(text: $raw).font(.footnote.monospaced()).frame(minHeight: 100)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                HStack {
                    PillButton(title: "Paste") { raw = Clipboard.paste() }
                    PillButton(title: "Scan QR") { showScanner = true }
                    Spacer()
                    Button("Inspect") { Task { await decode() } }.buttonStyle(.borderedProminent).disabled(raw.isEmpty)
                }
            }
            if let d = decoded { details(d) }
            if let message { Text(message).font(.footnote).foregroundStyle(Theme.positive) }
            ErrorText(message: error)
        }
        .navigationTitle("Load transaction").navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showScanner) { ScannerSheet { raw = $0; Task { await decode() } } }
    }

    @ViewBuilder private func details(_ d: [String: Any]) -> some View {
        let complete = d.bool("complete")
        Section("Transaction") {
            row("Status", d.str("status") ?? (complete ? "Complete" : "Partially signed"))
            if let t = d.str("txid") { row("TXID", Fmt.short(t, head: 12, tail: 12)) }
            row("Amount (to wallet)", model.amount(d.int("amount_sat") ?? 0, signed: true, withUnit: true))
            if let f = d.int("fee_sat") { row("Fee", "\(f) sat") }
            row("Size", "\(d.int("vsize") ?? 0) vB")
        }
        Section("Inputs (\(d.arr("inputs").count))") {
            ForEach(Array(d.arr("inputs").enumerated()), id: \.offset) { _, i in
                Text(i.str("address") ?? i.str("prevout") ?? "?").font(.footnote.monospaced()).textSelection(.enabled)
            }
        }
        Section("Outputs (\(d.arr("outputs").count))") {
            ForEach(Array(d.arr("outputs").enumerated()), id: \.offset) { _, o in
                VStack(alignment: .leading) {
                    Text(o.str("address") ?? "?").font(.footnote.monospaced()).textSelection(.enabled)
                    Text(model.amount(o.int("value_sat") ?? 0, withUnit: true) + (o.bool("is_mine") ? " · mine" : "")).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        Section {
            if d.bool("can_sign") {
                PasswordField(text: $password)
                Button("Sign") { Task { await signOrBroadcast(broadcast: false) } }
            }
            if complete {
                Button("Broadcast") { Task { await signOrBroadcast(broadcast: true) } }.buttonStyle(.borderedProminent)
            }
            if let t = d.str("tx") {
                PillButton(title: "Copy transaction") { Clipboard.copy(t) }
                if !complete { NavigationLink("Show as QR (air-gapped signing)") { PSBTQRView(psbt: t) } }
            }
        }
        .disabled(busy)
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack { Text(k).foregroundStyle(.secondary); Spacer(); Text(v).multilineTextAlignment(.trailing).textSelection(.enabled) }.font(.subheadline)
    }

    private func decode() async {
        error = nil; message = nil
        do { decoded = try await model.callDict("ios_decode_tx", ["raw": raw]) }
        catch { decoded = nil; self.error = error.localizedDescription }
    }

    private func signOrBroadcast(broadcast: Bool) async {
        guard let t = decoded?.str("tx") else { return }
        busy = true; defer { busy = false }
        if broadcast, !(await security.guardAction(required: security.requireForBroadcast, reason: "Broadcast transaction")) {
            error = "Authentication failed."; return
        }
        do {
            let r = try await model.callDict("ios_sign_broadcast", ["tx": t, "password": model.pw(password), "broadcast": broadcast])
            if r.bool("broadcast") { message = "Broadcast: " + (r.str("txid") ?? ""); await model.refresh() }
            else if r.bool("complete") { message = "Signed. Ready to broadcast."; raw = r.str("hex") ?? raw }
            else { message = "Partially signed."; raw = r.str("psbt") ?? raw }
            password = ""
            await decode()
        } catch { self.error = error.localizedDescription }
    }
}

// MARK: - PSBT as QR (base43, Electrum format) for hardware / air-gapped signers

struct PSBTQRView: View {
    @EnvironmentObject var model: AppModel
    let psbt: String
    @State private var data: String?
    @State private var tooBig = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 14) {
            if let data, !tooBig {
                QRCodeView(text: data).frame(width: 300, height: 300)
                Text("Scan this with your offline signer, sign, then scan the signed result back with “Load transaction → Scan QR”.")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal)
            } else if tooBig {
                Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundStyle(Theme.warning)
                Text("This transaction is too large for one QR code. Use Copy or Share and move the PSBT as a file or text.")
                    .multilineTextAlignment(.center).padding(.horizontal)
            } else if let error { ErrorText(message: error) } else { ProgressView() }
            HStack {
                PillButton(title: "Copy PSBT (base64)") { Clipboard.copy(psbt) }
                ShareLink(item: psbt) { Text("Share").font(.subheadline.weight(.medium)) }
            }
            Spacer()
        }
        .padding()
        .navigationTitle("PSBT QR").navigationBarTitleDisplayMode(.inline)
        .task {
            do {
                let r = try await model.callDict("ios_tx_qr", ["tx": psbt])
                tooBig = !r.bool("fits_in_qr"); data = r.str("data")
            } catch { self.error = error.localizedDescription }
        }
    }
}

// MARK: - Console (debug)

struct ConsoleView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var security: SecurityManager
    @State private var unlocked = false
    @State private var lockMessage = "Authenticate to use the developer console."
    @State private var input = ""
    @State private var log = "Electrum console. Objects: wallet, network, daemon, config, commands.\nExample: wallet.get_receiving_addresses()[:3]\n"
    @State private var busy = false

    /// The console runs arbitrary Python inside the wallet process (it can reach the seed of an unencrypted
    /// wallet), so it is locked behind Face ID / passcode every time it is opened and re-locks on leave.
    var body: some View {
        Group {
            if unlocked { consoleContent }
            else {
                VStack(spacing: 14) {
                    Image(systemName: "lock.fill").font(.largeTitle).foregroundStyle(.secondary)
                    Text("Developer console").font(.headline)
                    Text(lockMessage).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("Unlock") { Task { await unlock() } }.buttonStyle(.borderedProminent)
                }
                .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.background)
                .navigationTitle("Console").navigationBarTitleDisplayMode(.inline)
            }
        }
        .task { if !unlocked { await unlock() } }
        .onDisappear { lockAgain() }
    }

    private func unlock() async {
        guard security.canAuthenticate else { lockMessage = "Set a device passcode to use the console."; return }
        guard await security.authenticate("Open the developer console") else { lockMessage = "Authentication failed."; return }
        do { _ = try await model.rpc.call("ios_console_arm", ["enable": true, "seconds": 600]); unlocked = true }
        catch { lockMessage = error.localizedDescription }
    }

    private func lockAgain() {
        unlocked = false
        Task { _ = try? await model.rpc.call("ios_console_arm", ["enable": false]) }
    }

    private var consoleContent: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    Text(log).font(.system(.caption, design: .monospaced)).frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled).padding(10).id("end")
                }.onChange(of: log) { _ in proxy.scrollTo("end", anchor: .bottom) }
            }
            Divider()
            HStack {
                TextField(">>> python", text: $input).font(.system(.body, design: .monospaced))
                    .textInputAutocapitalization(.never).autocorrectionDisabled().onSubmit { Task { await run() } }
                Button { Task { await run() } } label: { Image(systemName: busy ? "hourglass" : "return") }.disabled(input.isEmpty || busy)
            }.padding(10)
        }
        .background(Theme.background)
        .navigationTitle("Console").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .primaryAction) { Button("Clear") { log = "" } } }
    }

    private func run() async {
        let code = input; input = ""; busy = true; defer { busy = false }
        log += ">>> \(code)\n"
        do { log += (try await model.callDict("ios_console", ["code": code]).str("output") ?? "") }
        catch { log += "error: \(error.localizedDescription)\n" }
    }
}

// MARK: - Lightning

struct LightningView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var security: SecurityManager
    @State private var info: [String: Any] = [:]
    @State private var loaded = false
    @State private var error: String?
    @State private var showOpen = false
    @State private var closing: [String: Any]?
    @State private var force = false
    @State private var password = ""

    var body: some View {
        List {
            if loaded && !info.bool("enabled") {
                Text("Lightning is not enabled for this wallet. Standard (seed) wallets created by Electrum 4.x can have Lightning; watch-only and imported-key wallets cannot.").foregroundStyle(.secondary)
            }
            if info.bool("enabled") {
                Section("Node ID") {
                    Text(info.str("node_id") ?? "").font(.footnote.monospaced()).textSelection(.enabled)
                    PillButton(title: "Copy") { Clipboard.copy(info.str("node_id") ?? "") }
                }
                Section("Channels (\(info.arr("channels").count))") {
                    if info.arr("channels").isEmpty { Text("No channels yet.").foregroundStyle(.secondary) }
                    ForEach(Array(info.arr("channels").enumerated()), id: \.offset) { _, c in channelRow(c) }
                }
                Section { Button("Open channel…") { showOpen = true } }
            }
            ErrorText(message: error)
        }
        .navigationTitle("Lightning").navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
        .sheet(isPresented: $showOpen, onDismiss: { Task { await load() } }) { OpenChannelSheet() }
        .alert("Close channel", isPresented: Binding(get: { closing != nil }, set: { if !$0 { closing = nil } })) {
            if model.hasPassword { SecureField("Wallet password", text: $password) }
            Button("Cooperative close") { Task { await close(force: false) } }
            Button("Force close", role: .destructive) { Task { await close(force: true) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Cooperative close is preferred. Force close broadcasts your latest commitment and locks funds for a delay.") }
    }

    private func channelRow(_ c: [String: Any]) -> some View {
        let local = c.int("local_balance_sat") ?? 0, remote = c.int("remote_balance_sat") ?? 0
        let cap = max(c.int("capacity_sat") ?? (local + remote), 1)
        return VStack(alignment: .leading, spacing: 6) {
            HStack { Text(c.str("alias") ?? "peer").font(.headline).lineLimit(1); Spacer()
                Text(c.str("state") ?? "").font(.caption).padding(.horizontal, 8).padding(.vertical, 2)
                    .background(Theme.accent.opacity(0.2), in: Capsule()) }
            ProgressView(value: Double(local), total: Double(cap)).tint(Theme.positive)
            HStack { Text("Local \(model.amount(local, withUnit: true))"); Spacer(); Text("Remote \(model.amount(remote, withUnit: true))") }.font(.caption)
            HStack { Text("Can send \(model.amount(c.int("can_send_sat") ?? 0))"); Spacer(); Text("Can receive \(model.amount(c.int("can_receive_sat") ?? 0))") }
                .font(.caption2).foregroundStyle(.secondary)
            Text("Capacity \(model.amount(cap, withUnit: true))").font(.caption2).foregroundStyle(.secondary)
            if !(c.bool("is_backup")) { Button("Close…", role: .destructive) { closing = c }.font(.caption) }
        }.padding(.vertical, 4)
    }

    private func load() async {
        do { info = try await model.callDict("ios_lightning"); loaded = true; error = nil }
        catch { self.error = error.localizedDescription }
    }

    private func close(force: Bool) async {
        guard let c = closing, let cp = c.str("channel_point") else { return }
        guard await security.guardAction(required: security.requireForBroadcast, reason: "Close Lightning channel") else { error = "Authentication failed."; return }
        do {
            try await model.call("ios_close_channel", ["channel_point": cp, "force": force, "password": model.pw(password)])
            password = ""; await load()
        } catch { self.error = error.localizedDescription }
    }
}

struct OpenChannelSheet: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var security: SecurityManager
    @Environment(\.dismiss) private var dismiss
    @State private var node = ""
    @State private var amount = ""
    @State private var password = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section(header: Text("Remote node"), footer: Text("node_id@host:port")) {
                    TextField("pubkey@host:port", text: $node, axis: .vertical).textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                Section("Funding amount") { TextField("Amount (\(model.unit))", text: $amount).keyboardType(.decimalPad) }
                Section { PasswordField(text: $password) }
                ErrorText(message: error)
                Button { Task { await open() } } label: { HStack { if busy { ProgressView() }; Text("Open channel").frame(maxWidth: .infinity) } }
                    .disabled(busy || node.isEmpty || Fmt.parseAmount(amount, unit: model.unit) == nil)
            }
            .navigationTitle("Open channel").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
    }

    private func open() async {
        guard let sat = Fmt.parseAmount(amount, unit: model.unit) else { return }
        guard await security.guardAction(required: security.requireForBroadcast, reason: "Open Lightning channel") else { error = "Authentication failed."; return }
        busy = true; error = nil; defer { busy = false }
        do { try await model.call("ios_open_channel", ["connection_string": node, "amount_sat": sat, "password": model.pw(password)]); dismiss() }
        catch { self.error = error.localizedDescription }
    }
}

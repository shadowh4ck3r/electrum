import SwiftUI

struct NetworkView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var info: [String: Any] = [:]
    @State private var autoConnect = true
    @State private var server = ""
    @State private var proxyOn = false
    @State private var proxyMode = "socks5"
    @State private var proxyHost = "127.0.0.1"
    @State private var proxyPort = "9050"
    @State private var message: String?
    @State private var isError = false
    @State private var testing = false
    @State private var loaded = false

    private var orbotOn: Bool { proxyOn && proxyHost == "127.0.0.1" && proxyPort == "9050" }

    var body: some View {
        Form {
            Section("Connection") {
                row("Status", info.bool("connected") ? "Connected" : "Not connected")
                row("Server", info.str("server_display") ?? "–")
                row("Block height", info.int("height").map { "\($0)" } ?? "–")
                row("Server height", info.int("server_height").map { "\($0)" } ?? "–")
                row("Chains", info.int("chains").map { "\($0)" } ?? "–")
            }
            Section(header: Text("Server"), footer: Text("Format host:port:s (s = SSL, t = plain TCP). With auto-connect on, Electrum picks and switches servers for you.")) {
                Toggle("Select server automatically", isOn: $autoConnect)
                TextField("host:port:s", text: $server).textInputAutocapitalization(.never).autocorrectionDisabled().disabled(autoConnect)
                if !autoConnect, let known = info["known_servers"] as? [String], !known.isEmpty {
                    Picker("Known servers", selection: $server) {
                        Text("Custom").tag(server)
                        ForEach(known.prefix(60), id: \.self) { Text($0).tag($0) }
                    }
                }
            }
            Section(header: Text("Privacy"), footer: Text("Route all Electrum server traffic through Tor. Install Orbot, start it, and keep it running (VPN mode or SOCKS on 127.0.0.1:9050).")) {
                Toggle("Route via Orbot / SOCKS5 proxy", isOn: Binding(get: { orbotOn }, set: { on in
                    proxyOn = on
                    if on { proxyMode = "socks5"; proxyHost = "127.0.0.1"; proxyPort = "9050" }
                }))
                Toggle("Use custom proxy", isOn: $proxyOn)
                if proxyOn {
                    Picker("Type", selection: $proxyMode) { Text("SOCKS5").tag("socks5"); Text("SOCKS4").tag("socks4") }.pickerStyle(.segmented)
                    TextField("Host", text: $proxyHost).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Port", text: $proxyPort).keyboardType(.numberPad)
                    Button { Task { await test() } } label: { HStack { if testing { ProgressView() }; Text("Test proxy connection") } }.disabled(testing)
                }
            }
            if let message { Section { Text(message).font(.footnote).foregroundStyle(isError ? Theme.negative : Theme.positive) } }
            Section { Button("Apply network settings") { Task { await apply() } }.buttonStyle(.borderedProminent) }
            if let peers = info["peers"] as? [String], !peers.isEmpty {
                Section("Connected peers (\(peers.count))") { ForEach(peers, id: \.self) { Text($0).font(.footnote.monospaced()) } }
            }
        }
        .navigationTitle("Network").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        .task { await load() }
        .refreshable { await load() }
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack { Text(k).foregroundStyle(.secondary); Spacer(); Text(v).multilineTextAlignment(.trailing) }
    }

    private func load() async {
        guard let i = try? await model.rpc.call("ios_network_info") as? [String: Any] else { return }
        info = i
        if !loaded {
            autoConnect = i.bool("auto_connect")
            server = i.str("server") ?? ""
            if let p = i.dict("proxy") { proxyOn = p.bool("enabled"); proxyMode = p.str("mode") ?? "socks5"
                proxyHost = p.str("host").flatMap { $0.isEmpty ? nil : $0 } ?? "127.0.0.1"
                proxyPort = p.str("port").flatMap { $0.isEmpty ? nil : $0 } ?? "9050" }
            loaded = true
        }
    }

    private func test() async {
        testing = true; defer { testing = false }
        guard let p = Int(proxyPort) else { message = "Port must be a number."; isError = true; return }
        if let r = try? await model.rpc.call("ios_test_proxy", ["host": proxyHost, "port": p]) as? [String: Any] {
            message = r.str("message"); isError = !r.bool("ok")
        }
    }

    private func apply() async {
        var p: [String: Any] = ["auto_connect": autoConnect, "proxy_enabled": proxyOn,
                                "proxy_mode": proxyMode, "proxy_host": proxyHost, "proxy_port": proxyPort]
        if !autoConnect && !server.isEmpty { p["server"] = server }
        do { try await model.rpc.call("ios_set_network", p); message = "Network settings applied."; isError = false; await load() }
        catch { message = error.localizedDescription; isError = true }
    }
}

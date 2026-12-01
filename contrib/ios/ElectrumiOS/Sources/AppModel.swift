import Foundation
import SwiftUI

struct HistoryItem: Identifiable {
    let id: String          // txid
    let amountSat: Int
    let label: String
    let confirmations: Int
    let date: String
}

@MainActor
final class AppModel: ObservableObject {
    enum Phase: Equatable { case starting, ready, failed(String) }

    @Published var phase: Phase = .starting
    @Published var walletPath: String?
    @Published var balance: [String: String] = [:]
    @Published var history: [HistoryItem] = []
    @Published var receiveAddress = ""
    @Published var addresses: [String] = []
    @Published var syncing = false
    @Published var errorMessage: String?

    let dataDir: URL
    var walletsDir: URL { dataDir.appendingPathComponent("wallets", isDirectory: true) }
    let rpc: RPCClient

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("electrum", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir.appendingPathComponent("wallets", isDirectory: true),
            withIntermediateDirectories: true)
        dataDir = dir
        rpc = RPCClient(dataDir: dir)
    }

    // MARK: lifecycle
    private var started = false

    func start() {
        // Py_Initialize must run exactly once per process (SwiftUI may re-run .task on scene changes).
        guard !started else { return }
        started = true
        try? FileManager.default.removeItem(at: dataDir.appendingPathComponent("rpc_info.json"))
        try? FileManager.default.removeItem(at: startupLogURL)
        let dataPath = dataDir.path
        let bundle = Bundle.main.bundlePath
        let home = bundle + "/python"
        let paths = [home + "/lib/python3.13", home + "/lib/python3.13/lib-dynload", bundle + "/app", bundle + "/app_packages"]
        // Secondary threads get a 512 KB stack by default; CPython + Electrum's imports and wallet
        // code recurse deeply, so give the interpreter thread a desktop-sized stack.
        let pyThread = Thread { [weak self] in
            let rc = PythonRunner.runDaemon(withDataDir: dataPath, pythonHome: home, modulePaths: paths)
            NSLog("Electrum core exited with code \(rc)")
            if rc != 0 {
                Task { @MainActor in
                    guard let self else { return }
                    self.phase = .failed(self.failureText("Electrum core exited with code \(rc)."))
                }
            }
        }
        pyThread.name = "electrum-python"
        pyThread.stackSize = 32 * 1024 * 1024
        pyThread.qualityOfService = .userInitiated
        pyThread.start()
        Task {
            do { try await rpc.waitUntilReady(); phase = .ready }
            catch { phase = .failed(failureText(error.localizedDescription)) }
        }
    }

    private var startupLogURL: URL { dataDir.appendingPathComponent("startup_error.log") }

    /// Appends the Python traceback (if the core wrote one) so failures are visible on screen.
    private func failureText(_ base: String) -> String {
        guard let log = try? String(contentsOf: startupLogURL, encoding: .utf8), !log.isEmpty else { return base }
        return base + "\n\n" + String(log.suffix(4000))
    }

    // MARK: wallet files
    /// Copies a user-picked wallet file into the app sandbox and returns its new path.
    func importWalletFile(_ url: URL) throws -> String {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var name = url.lastPathComponent
        var dest = walletsDir.appendingPathComponent(name)
        var n = 1
        while FileManager.default.fileExists(atPath: dest.path) {
            name = "\(url.lastPathComponent)_\(n)"; n += 1
            dest = walletsDir.appendingPathComponent(name)
        }
        try FileManager.default.copyItem(at: url, to: dest)
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: dest.path)
        return dest.path
    }

    func inspectWallet(path: String) async throws -> Bool {
        let r = try await rpc.call("ios_inspect_wallet", ["path": path]) as? [String: Any]
        return (r?["encrypted"] as? Bool) ?? false
    }

    func listLocalWallets() -> [String] {
        let items = (try? FileManager.default.contentsOfDirectory(atPath: walletsDir.path)) ?? []
        return items.filter { !$0.hasPrefix(".") }.sorted().map { walletsDir.appendingPathComponent($0).path }
    }

    func openWallet(path: String, password: String?) async throws {
        var p: [String: Any] = ["wallet_path": path]
        if let password, !password.isEmpty { p["password"] = password }
        try await rpc.call("load_wallet", p)
        walletPath = path
        await refresh()
    }

    func createWallet(name: String, password: String) async throws -> String {
        let path = walletsDir.appendingPathComponent(name).path
        let r = try await rpc.call("create", ["wallet_path": path, "password": password, "encrypt_file": true]) as? [String: Any]
        try await openWallet(path: path, password: password)
        return (r?["seed"] as? String) ?? ""
    }

    func restoreWallet(name: String, seedOrKeys: String, password: String) async throws {
        let path = walletsDir.appendingPathComponent(name).path
        try await rpc.call("restore", ["text": seedOrKeys, "wallet_path": path, "password": password, "encrypt_file": true])
        try await openWallet(path: path, password: password)
    }

    func closeWallet() async {
        if let walletPath { _ = try? await rpc.call("close_wallet", ["wallet_path": walletPath]) }
        walletPath = nil; balance = [:]; history = []; addresses = []; receiveAddress = ""
    }

    // MARK: data
    func refresh() async {
        guard let wp = walletPath else { return }
        syncing = true; defer { syncing = false }
        do {
            if let b = try await rpc.call("getbalance", ["wallet_path": wp]) as? [String: Any] {
                balance = b.mapValues { "\($0)" }
            }
            if let items = try await rpc.call("onchain_history", ["wallet_path": wp]) as? [[String: Any]] {
                history = items.map {
                    HistoryItem(id: $0["txid"] as? String ?? UUID().uuidString,
                                amountSat: ($0["amount_sat"] as? Int) ?? 0,
                                label: $0["label"] as? String ?? "",
                                confirmations: ($0["confirmations"] as? Int) ?? 0,
                                date: $0["date"] as? String ?? "unconfirmed")
                }.reversed()
            }
            if let a = try await rpc.call("getunusedaddress", ["wallet_path": wp]) as? String { receiveAddress = a }
            if let l = try await rpc.call("listaddresses", ["wallet_path": wp]) as? [String] { addresses = l }
        } catch { errorMessage = error.localizedDescription }
    }

    /// Builds, signs and broadcasts. Amount in BTC as a string, or "!" for max.
    func send(to address: String, amountBTC: String, feerate: String?, password: String?) async throws -> String {
        guard let wp = walletPath else { throw RPCError(message: "No wallet open") }
        var p: [String: Any] = ["wallet_path": wp, "destination": address, "amount": amountBTC, "addtransaction": true]
        if let feerate, !feerate.isEmpty { p["feerate"] = feerate }
        if let password, !password.isEmpty { p["password"] = password }
        guard let tx = try await rpc.call("payto", p) as? String else { throw RPCError(message: "Could not create transaction") }
        let txid = try await rpc.call("broadcast", ["tx": tx])
        await refresh()
        return "\(txid)"
    }

    func revealSeed(password: String?) async throws -> String {
        guard let wp = walletPath else { return "" }
        var p: [String: Any] = ["wallet_path": wp]
        if let password, !password.isEmpty { p["password"] = password }
        return try await rpc.call("getseed", p) as? String ?? ""
    }
}

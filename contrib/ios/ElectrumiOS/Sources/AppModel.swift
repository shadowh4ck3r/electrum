import Foundation
import SwiftUI

enum AppTab: Hashable { case history, send, receive, addresses, more }

@MainActor
final class AppModel: ObservableObject {
    enum Phase: Equatable { case starting, ready, failed(String) }

    @Published var phase: Phase = .starting
    @Published var walletPath: String?
    @Published var hasPassword = false
    @Published var status = WalletStatus()
    @Published var history: [HistoryItem] = []
    @Published var receiveAddress = ""
    @Published var feeOptions: [FeeOption] = []
    @Published var errorMessage: String?
    /// Tap-to-hide privacy mode: masks every BTC / fiat amount as ••••••
    @Published var privacyMode: Bool = UserDefaults.standard.bool(forKey: "privacy_mode") {
        didSet { UserDefaults.standard.set(privacyMode, forKey: "privacy_mode") }
    }

    // cross-tab state
    @Published var selectedTab: AppTab = .history
    @Published var selectedCoins: Set<String> = []      // coin control: outpoints chosen for the next payment
    @Published var pendingPayment: PaymentURI?          // set by QR scan / coin "spend selected"

    let dataDir: URL
    var walletsDir: URL { dataDir.appendingPathComponent("wallets", isDirectory: true) }
    let rpc: RPCClient

    var unit: String { status.baseUnit }

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("electrum", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir.appendingPathComponent("wallets", isDirectory: true),
            withIntermediateDirectories: true)
        Self.hardenStorage(dir)
        dataDir = dir
        rpc = RPCClient(dataDir: dir)
    }

    /// Wallet files must never be silently copied to iCloud / iTunes backups, and stay encrypted at
    /// rest by iOS until the first unlock after boot (needed for background refresh).
    private static func hardenStorage(_ dir: URL) {
        let fm = FileManager.default
        for var u in [dir, dir.appendingPathComponent("wallets", isDirectory: true)] {
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? u.setResourceValues(values)
            try? fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                  ofItemAtPath: u.path)
        }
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

    // MARK: generic bridge calls (always async => the main thread is never blocked)

    /// Calls an `ios_*` method, adding the current wallet path as `path`.
    @discardableResult
    func call(_ method: String, _ params: [String: Any] = [:]) async throws -> Any {
        var p = params
        if let wp = walletPath, p["path"] == nil { p["path"] = wp }
        return try await rpc.call(method, p)
    }
    func callDict(_ method: String, _ params: [String: Any] = [:]) async throws -> [String: Any] {
        (try await call(method, params) as? [String: Any]) ?? [:]
    }
    func callArray(_ method: String, _ params: [String: Any] = [:]) async throws -> [[String: Any]] {
        (try await call(method, params) as? [[String: Any]]) ?? []
    }
    func pw(_ s: String) -> Any { s.isEmpty ? NSNull() : s }

    // MARK: wallet files
    /// Copies a user-picked wallet file into the app sandbox and returns its new path.
    /// Desktop wallet files usually have NO extension (`default_wallet`), so nothing here depends on one.
    func importWalletFile(_ url: URL) throws -> String {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let fm = FileManager.default
        try fm.createDirectory(at: walletsDir, withIntermediateDirectories: true)
        let base = url.lastPathComponent.isEmpty ? "wallet" : url.lastPathComponent
        var name = base
        var dest = walletsDir.appendingPathComponent(name)
        var n = 1
        while fm.fileExists(atPath: dest.path) {
            name = "\(base)_\(n)"; n += 1
            dest = walletsDir.appendingPathComponent(name)
        }
        // Coordinated read also works for files that live in iCloud Drive / other providers.
        var coordError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordError) { readURL in
            do { try fm.copyItem(at: readURL, to: dest) } catch { copyError = error }
        }
        if let e = coordError ?? copyError { throw e }
        try? fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                              ofItemAtPath: dest.path)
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
        resetWalletState()
        walletPath = path
        selectedTab = .history
        if let info = try? await callDict("ios_wallet_info") { hasPassword = info.bool("has_password") }
        await refresh()
        await loadFeeOptions()
    }

    private func resetWalletState() {
        status = WalletStatus(); history = []; receiveAddress = ""; selectedCoins = []; pendingPayment = nil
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
        walletPath = nil
        resetWalletState()
    }

    // MARK: data
    private var refreshing = false

    func refresh() async {
        guard walletPath != nil, !refreshing else { return }
        refreshing = true; defer { refreshing = false }
        do {
            status = WalletStatus(try await callDict("ios_status"))
            history = try await callArray("ios_history").map(HistoryItem.init)
            if let a = try await call("ios_unused_address") as? String { receiveAddress = a }
        } catch { errorMessage = error.localizedDescription }
    }

    func loadFeeOptions() async {
        if let d = try? await rpc.call("ios_fee_info") as? [String: Any] {
            feeOptions = d.arr("etas").map(FeeOption.init)
        }
    }

    // MARK: formatting shortcuts bound to the live unit / rate
    static let mask = "••••••"
    func amount(_ sat: Int, signed: Bool = false, withUnit: Bool = false) -> String {
        if privacyMode { return withUnit ? Self.mask + " " + unit : Self.mask }
        return Fmt.amount(sat, unit: unit, signed: signed, withUnit: withUnit)
    }
    func fiat(_ sat: Int) -> String? {
        guard status.fiatEnabled else { return nil }
        if privacyMode { return Self.mask }
        return Fmt.fiat(sat, rate: status.fiatRate, ccy: status.fiatCcy)
    }

    // MARK: sending
    func previewSend(to address: String, amountSat: Int?, max: Bool, feeRate: String, rbf: Bool) async throws -> TxPreview {
        var p: [String: Any] = ["destination": address, "amount_sat": max ? "!" : (amountSat ?? 0),
                                "fee_rate": feeRate, "rbf": rbf]
        if !selectedCoins.isEmpty { p["coins"] = Array(selectedCoins) }
        return TxPreview(try await callDict("ios_make_tx", p))
    }

    /// Signs (needs the wallet password if it has one) and broadcasts a previously previewed transaction.
    func signAndBroadcast(psbt: String, password: String, label: String) async throws -> String {
        let r = try await callDict("ios_sign_broadcast", ["tx": psbt, "password": pw(password), "broadcast": true, "label": label])
        selectedCoins = []
        await refresh()
        return r.str("txid") ?? ""
    }

    func revealSeed(password: String?) async throws -> String {
        guard let wp = walletPath else { return "" }
        var p: [String: Any] = ["wallet_path": wp]
        if let password, !password.isEmpty { p["password"] = password }
        return try await rpc.call("getseed", p) as? String ?? ""
    }
}

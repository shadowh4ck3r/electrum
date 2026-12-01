import CryptoKit
import SwiftUI
import UserNotifications
import BackgroundTasks

/// Local transaction alerts. The Python bridge queues `new_transaction` / `verified` events
/// (see `ios_poll_events`); this class polls them, de-duplicates by "txid:status" (persisted),
/// and posts `UNUserNotificationCenter` banners. Also owns the BGAppRefreshTask.
let electrumRefreshTaskID = "org.electrum.ios.refresh"

@MainActor
final class NotificationManager: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationManager()

    private let d = UserDefaults.standard
    @Published var alertsEnabled: Bool { didSet { d.set(alertsEnabled, forKey: "notif_enabled"); if alertsEnabled { Task { await requestAuthorization() } } } }
    @Published var hideAmountsOnLockScreen: Bool { didSet { d.set(hideAmountsOnLockScreen, forKey: "notif_hide_amounts") } }
    @Published var permissionDenied = false

    weak var model: AppModel?
    private var lastSeq = 0
    private var seen: [String: String]            // txid -> "unconfirmed" | "confirmed"  (persisted)

    override init() {
        alertsEnabled = UserDefaults.standard.bool(forKey: "notif_enabled")
        hideAmountsOnLockScreen = UserDefaults.standard.object(forKey: "notif_hide_amounts") as? Bool ?? true
        // Only hashed transaction ids are persisted (UserDefaults lands in device backups); drop legacy raw txids.
        seen = ((UserDefaults.standard.dictionary(forKey: "notif_seen") as? [String: String]) ?? [:])
            .filter { $0.key.count == 20 }
        super.init()
        UNUserNotificationCenter.current().delegate = self
    }

    // Show banners + sound while the app is in the foreground too.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    @discardableResult
    func requestAuthorization() async -> Bool {
        let ok = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        permissionDenied = !ok
        return ok
    }

    private func key(_ txid: String) -> String {
        SHA256.hash(data: Data(("seen:" + txid).utf8)).prefix(10).map { String(format: "%02x", $0) }.joined()
    }

    private func persistSeen() {
        if seen.count > 2000 { seen = Dictionary(uniqueKeysWithValues: Array(seen.suffix(1000))) }
        d.set(seen, forKey: "notif_seen")
    }

    // MARK: polling
    /// Fetches new bridge events and notifies. Safe to call often.
    func poll() async {
        guard let model, model.walletPath != nil else { return }
        guard let r = try? await model.rpc.call("ios_poll_events", ["since": lastSeq]) as? [String: Any] else { return }
        let events = r.arr("events")
        lastSeq = max(lastSeq, r.int("latest") ?? lastSeq)
        for e in events { await handle(e, unit: model.unit) }
    }

    private func handle(_ e: [String: Any], unit: String) async {
        guard let txid = e.str("txid"), let kind = e.str("kind") else { return }
        let amount = e.int("amount_sat") ?? 0
        let height = e.int("height") ?? 0
        switch kind {
        case "received", "sent":
            if height > 0 {                       // already confirmed when first seen = history, not news
                seen[key(txid)] = "confirmed"; persistSeen(); return
            }
            guard seen[key(txid)] == nil else { return }
            seen[key(txid)] = "unconfirmed"; persistSeen()
            await post(id: "\(txid):unconfirmed",
                       title: kind == "received" ? "Bitcoin received" : "Transaction broadcast",
                       amount: amount, unit: unit, detail: kind == "received" ? "Incoming payment (unconfirmed)" : "Outgoing payment sent to the network")
        case "confirmed":
            // only alert for txs we told the user about while they were unconfirmed
            guard seen[key(txid)] == "unconfirmed" else { seen[key(txid)] = "confirmed"; persistSeen(); return }
            seen[key(txid)] = "confirmed"; persistSeen()
            await post(id: "\(txid):confirmed", title: "Transaction confirmed",
                       amount: amount, unit: unit, detail: amount >= 0 ? "Your incoming payment confirmed" : "Your payment confirmed")
        default: break
        }
    }

    private func post(id: String, title: String, amount: Int, unit: String, detail: String) async {
        guard alertsEnabled else { return }
        let c = UNMutableNotificationContent()
        c.title = title
        c.sound = .default
        let shown = hideAmountsOnLockScreen ? "Open Electrum to see the amount." : Fmt.amount(abs(amount), unit: unit, withUnit: true)
        c.body = hideAmountsOnLockScreen ? detail + ". " + shown : "\(shown) · \(detail)"
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: c, trigger: nil))
    }

    func sendTest() async {
        guard await requestAuthorization() else { return }
        let c = UNMutableNotificationContent()
        c.title = "Electrum test notification"
        c.body = hideAmountsOnLockScreen ? "Amounts are hidden on the lock screen." : "Example: +0.00012345 BTC received"
        c.sound = .default
        let t = UNTimeIntervalNotificationTrigger(timeInterval: 2, repeats: false)
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: t))
    }

    // MARK: background refresh (BGAppRefreshTask)
    /// Must be called once, before the app finishes launching (ElectrumApp.init).
    nonisolated static func registerBackgroundTask() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: electrumRefreshTaskID, using: nil) { task in
            guard let task = task as? BGAppRefreshTask else { return }
            Task { @MainActor in NotificationManager.shared.handleRefresh(task) }
        }
    }

    func scheduleRefresh() {
        let req = BGAppRefreshTaskRequest(identifier: electrumRefreshTaskID)
        req.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(req)
    }

    /// iOS gives ~30 s. If the Electrum core is alive and a wallet is open (unlocked earlier in this
    /// process) we let it sync, then deliver any new events. Encrypted wallets cannot be opened headlessly,
    /// because the password is never stored.
    private func handleRefresh(_ task: BGAppRefreshTask) {
        scheduleRefresh()
        let work = Task { @MainActor in
            if let model, model.phase == .ready, model.walletPath != nil {
                for _ in 0..<6 { await model.refresh(); await poll(); try? await Task.sleep(nanoseconds: 4_000_000_000) }
            }
            task.setTaskCompleted(success: true)
        }
        task.expirationHandler = { work.cancel(); task.setTaskCompleted(success: false) }
    }
}

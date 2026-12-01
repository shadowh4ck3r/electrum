import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var security: SecurityManager
    @EnvironmentObject var notifications: NotificationManager
    @AppStorage("app_appearance") private var appearance = "system"
    @State private var prefs: [String: Any] = [:]
    @State private var baseUnit = "BTC"
    @State private var fxOn = false
    @State private var fxCcy = "USD"
    @State private var fxExchange = ""
    @State private var lockError: String?

    var body: some View {
        Form {
            Section("Appearance") {
                Picker("Theme", selection: $appearance) {
                    Text("System").tag("system"); Text("Light").tag("light"); Text("Dark").tag("dark")
                }.pickerStyle(.segmented)
            }

            Section(header: Text("Units & fiat")) {
                Picker("Base unit", selection: $baseUnit) { ForEach(["BTC", "mBTC", "bits", "sat"], id: \.self) { Text($0).tag($0) } }
                    .onChange(of: baseUnit) { _ in Task { await save() } }
                Toggle("Show fiat values", isOn: $fxOn).onChange(of: fxOn) { _ in Task { await save() } }
                if fxOn {
                    let ccys = (prefs["currencies"] as? [String]) ?? [fxCcy]
                    Picker("Currency", selection: $fxCcy) { ForEach(ccys, id: \.self) { Text($0).tag($0) } }
                        .onChange(of: fxCcy) { _ in Task { await save(); await reloadPrefs() } }
                    let exchanges = (prefs["exchanges"] as? [String]) ?? []
                    if !exchanges.isEmpty {
                        Picker("Rate source", selection: $fxExchange) { ForEach(exchanges, id: \.self) { Text($0).tag($0) } }
                            .onChange(of: fxExchange) { _ in Task { await save() } }
                    }
                }
            }

            Section(header: Text("Security"), footer: Text("Face ID / Touch ID falls back to your device passcode. Amounts and addresses are hidden in the app switcher whether or not the lock is on.")) {
                Toggle("Lock app with \(security.biometryName)", isOn: Binding(get: { security.lockEnabled }, set: { on in
                    if on { Task { if !(await security.enableLock()) { lockError = "Could not enable the lock. Is a passcode set on this device?" } } }
                    else { Task { if await security.authenticate("Disable app lock") { security.lockEnabled = false } } }
                }))
                if security.lockEnabled {
                    Picker("Auto-lock", selection: $security.autoLock) { ForEach(AutoLock.allCases) { Text($0.rawValue).tag($0) } }
                }
                Toggle("Require \(security.biometryName) to broadcast", isOn: $security.requireForBroadcast)
                Toggle("Require \(security.biometryName) to view seed", isOn: $security.requireForSeed)
                Toggle("Require \(security.biometryName) to export private keys", isOn: $security.requireForKeys)
                Toggle("Hide balances (privacy mode)", isOn: $model.privacyMode)
                ErrorText(message: lockError)
            }

            Section(header: Text("Notifications"), footer: Text("Alerts fire while Electrum is running and during iOS background refresh (iOS decides when; it is never guaranteed). Encrypted wallets can only sync in the background after you have unlocked them in this session.")) {
                Toggle("Transaction alerts", isOn: $notifications.alertsEnabled)
                Toggle("Hide amounts on lock screen", isOn: $notifications.hideAmountsOnLockScreen)
                Button("Send test notification") { Task { await notifications.sendTest() } }
                if notifications.permissionDenied { Text("Notifications are disabled for Electrum in iOS Settings.").font(.footnote).foregroundStyle(Theme.negative) }
            }

            Section {
                NavigationLink { NetworkView() } label: { Label("Network", systemImage: "network") }
                NavigationLink { AboutView() } label: { Label("About", systemImage: "info.circle") }
            }
        }
        .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
        .task { await reloadPrefs() }
    }

    private func reloadPrefs() async {
        guard let p = try? await model.rpc.call("ios_get_preferences") as? [String: Any] else { return }
        prefs = p
        baseUnit = p.str("base_unit") ?? "BTC"
        fxOn = p.bool("fx_enabled")
        fxCcy = p.str("fx_currency") ?? "USD"
        fxExchange = p.str("fx_exchange") ?? ""
    }

    private func save() async {
        var p: [String: Any] = ["base_unit": baseUnit, "fx_enabled": fxOn, "fx_currency": fxCcy]
        if !fxExchange.isEmpty { p["fx_exchange"] = fxExchange }
        _ = try? await model.rpc.call("ios_set_preferences", p)
        await model.refresh()
    }
}

import SwiftUI

@main
struct ElectrumApp: App {
    @StateObject private var model = AppModel()
    @StateObject private var security = SecurityManager()
    @StateObject private var notifications = NotificationManager.shared
    @Environment(\.scenePhase) private var scenePhase
    /// "system" | "light" | "dark"
    @AppStorage("app_appearance") private var appearance = "system"

    init() {
        // BGTaskScheduler registration has to happen before the app finishes launching.
        NotificationManager.registerBackgroundTask()
    }

    private var colorScheme: ColorScheme? {
        switch appearance { case "light": return .light; case "dark": return .dark; default: return nil }
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                RootView()
                    .environmentObject(model)
                    .environmentObject(security)
                    .environmentObject(notifications)
                    .task { model.start(); notifications.model = model }
                if security.locked || security.obscured {
                    PrivacyShield().environmentObject(security).zIndex(10)
                }
            }
            .preferredColorScheme(colorScheme)
            .onChange(of: scenePhase) { phase in
                security.scenePhaseChanged(phase)
                if phase == .background { notifications.scheduleRefresh() }
            }
        }
    }
}

struct RootView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        switch model.phase {
        case .starting:
            VStack(spacing: 16) { Image("Logo").resizable().frame(width: 80, height: 80).clipShape(RoundedRectangle(cornerRadius: 18))
                ProgressView(); Text("Starting Electrum…") }
        case .failed(let msg):
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Could not start").font(.headline)
                    Text(msg).font(.system(.caption2, design: .monospaced)).textSelection(.enabled)
                }.padding()
            }
        case .ready:
            if model.walletPath == nil { WelcomeView() } else { WalletView() }
        }
    }
}

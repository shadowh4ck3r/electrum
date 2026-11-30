import SwiftUI

@main
struct ElectrumApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .task { model.start() }
        }
    }
}

struct RootView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        switch model.phase {
        case .starting:
            VStack(spacing: 16) { ProgressView(); Text("Starting Electrum…") }
        case .failed(let msg):
            VStack(spacing: 8) { Text("Could not start").font(.headline); Text(msg).font(.footnote) }.padding()
        case .ready:
            if model.walletPath == nil { WelcomeView() } else { WalletView() }
        }
    }
}

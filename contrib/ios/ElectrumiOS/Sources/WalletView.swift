import SwiftUI

/// Main wallet screen: status header (name, network state, balance) on top of the tab bar.
struct WalletView: View {
    @EnvironmentObject var model: AppModel
    @State private var showNetwork = false

    var body: some View {
        VStack(spacing: 0) {
            StatusHeader(showNetwork: $showNetwork)
            TabView(selection: $model.selectedTab) {
                HistoryView().tabItem { Label("History", systemImage: "clock") }.tag(AppTab.history)
                SendView().tabItem { Label("Send", systemImage: "arrow.up.circle") }.tag(AppTab.send)
                ReceiveView().tabItem { Label("Receive", systemImage: "arrow.down.circle") }.tag(AppTab.receive)
                AddressesView().tabItem { Label("Addresses", systemImage: "list.bullet") }.tag(AppTab.addresses)
                MoreView().tabItem { Label("More", systemImage: "ellipsis.circle") }.tag(AppTab.more)
            }
        }
        .background(Theme.background)
        .task {
            while !Task.isCancelled {
                await model.refresh()
                try? await Task.sleep(nanoseconds: 10_000_000_000)
            }
        }
        .task {
            NotificationManager.shared.model = model
            while !Task.isCancelled {
                await NotificationManager.shared.poll()
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
        .sheet(isPresented: $showNetwork) { NavigationStack { NetworkView() } }
    }
}

struct StatusHeader: View {
    @EnvironmentObject var model: AppModel
    @Binding var showNetwork: Bool

    private var s: WalletStatus { model.status }
    private var dotColor: Color {
        if s.connected { return s.synced ? Theme.positive : Theme.accent }
        return s.connecting ? Theme.warning : Theme.negative
    }
    private var host: String { s.server.split(separator: ":").first.map(String.init) ?? "" }
    private var statusText: String {
        if s.connected {
            let state = s.synced ? "Synced" : "Syncing…"
            return "\(state) · \(host) · #\(s.height)"
        }
        return s.connecting ? "Connecting…" : "Offline"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: model.hasPassword ? "lock.fill" : "lock.open").font(.caption).foregroundStyle(.secondary)
                Text(s.walletName.isEmpty ? "Wallet" : s.walletName).font(.headline).lineLimit(1)
                if s.watchingOnly { Text("watch-only").font(.caption2).padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Theme.warning.opacity(0.2), in: Capsule()) }
                if s.testnet { Text("testnet").font(.caption2).padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Theme.accent.opacity(0.2), in: Capsule()) }
                Spacer()
                Button { model.privacyMode.toggle() } label: {
                    Image(systemName: model.privacyMode ? "eye.slash" : "eye").foregroundStyle(.secondary)
                }.buttonStyle(.plain).padding(.trailing, 6)
                Button { showNetwork = true } label: {
                    HStack(spacing: 6) { StatusDot(color: dotColor); Text(statusText).font(.caption).lineLimit(1) }
                }.buttonStyle(.plain).foregroundStyle(.secondary)
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(model.amount(s.total)).font(.system(size: 32, weight: .bold, design: .rounded)).monospacedDigit()
                    .minimumScaleFactor(0.6).lineLimit(1)
                Text(model.unit).font(.title3.weight(.medium)).foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                if let f = model.fiat(s.total) { Text(f).foregroundStyle(.secondary) }
                if s.unconfirmed != 0 {
                    Text("\(model.amount(s.unconfirmed, signed: true)) unconfirmed").foregroundStyle(Theme.warning)
                }
            }.font(.subheadline)
        }
        .contentShape(Rectangle())
        .onTapGesture { withAnimation { model.privacyMode.toggle() } }   // tap the balance to hide / show
        .padding(.horizontal, 16).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card)
    }
}

import SwiftUI

/// About screen (layout inspired by BlueWallet's): icon, tagline, links, credits, warnings, diagnostics, license.
struct AboutView: View {
    @EnvironmentObject var model: AppModel
    @State private var about: [String: Any] = [:]
    @State private var showLicense = false

    private let githubURL = URL(string: "https://github.com/shadowh4ck3r/electrum")!
    private let websiteURL = URL(string: "https://electrum.org")!

    private var appVersion: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(v) (\(b))"
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                header
                linksCard
                creditsCard
                warningCard
                builtWithCard
                diagnosticsCard
                listCard
                Text("© Thomas Voegtlin / Electrum Contributors · © Toolsbrain")
                    .font(.caption2).foregroundStyle(.secondary).padding(.bottom, 20)
            }
            .padding(.horizontal, 16).padding(.top, 12)
        }
        .background(Theme.background)
        .navigationTitle("About").navigationBarTitleDisplayMode(.inline)
        .task { about = (try? await model.callDict("ios_about")) ?? [:] }
        .sheet(isPresented: $showLicense) { LicenseSheet() }
    }

    // MARK: header
    private var header: some View {
        VStack(spacing: 10) {
            Image("Logo").resizable().frame(width: 120, height: 120)
                .clipShape(RoundedRectangle(cornerRadius: 27, style: .continuous))
                .shadow(color: .black.opacity(0.25), radius: 12, y: 6)
            Text("Electrum for iOS").font(.title.bold())
            Text("iOS Edition by Toolsbrain").font(.subheadline).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                badge("App \(appVersion)")
                badge("Core \(about.str("electrum_version") ?? "…")")
            }.padding(.top, 2)
            Text("Free and open-source. Crafted by Bitcoin users.").font(.callout).multilineTextAlignment(.center).padding(.top, 6)
            Text("Always backup your keys!").font(.footnote).foregroundStyle(.secondary)
            Link(destination: githubURL) {
                Label("Star us on GitHub", systemImage: "star.fill").font(.headline)
                    .padding(.horizontal, 28).padding(.vertical, 14)
                    .background(Theme.accent.opacity(0.18), in: Capsule())
            }.padding(.top, 8)
        }
    }

    private func badge(_ t: String) -> some View {
        Text(t).font(.caption.weight(.semibold)).lineLimit(1).fixedSize(horizontal: true, vertical: false).padding(.horizontal, 10).padding(.vertical, 4)
            .background(Theme.accent.opacity(0.15), in: Capsule()).foregroundStyle(Theme.accent)
    }

    // MARK: cards
    private var linksCard: some View {
        VStack(spacing: 0) {
            Link(destination: githubURL) {
                HStack(spacing: 14) {
                    Image(systemName: "chevron.left.forwardslash.chevron.right").font(.title3).frame(width: 40, height: 40)
                        .background(Color(UIColor.tertiarySystemFill), in: Circle())
                    Text("GitHub").font(.headline)
                    Spacer()
                    Text("shadowh4ck3r/electrum").font(.caption).foregroundStyle(.secondary)
                    Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(.secondary)
                }.padding(14)
            }.buttonStyle(.plain)
        }
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var creditsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Credits & independence", systemImage: "person.2.fill").font(.headline)
            Text("iOS Port & UI/UX by Toolsbrain").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent)
            Text("Powered by the open-source Electrum Bitcoin Wallet core (© Electrum Technologies GmbH and contributors).").font(.footnote)
            Text("Independent iOS edition developed and maintained by Toolsbrain. Not affiliated with or endorsed by Electrum Technologies GmbH.")
                .font(.footnote).foregroundStyle(.secondary)
        }.card()
    }

    private var warningCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Backup & sideloading warning", systemImage: "exclamationmark.triangle.fill").font(.headline).foregroundStyle(Theme.warning)
            Text("Keep an offline backup of your wallet seed phrase (on paper, never in a screenshot or cloud note).").font(.footnote)
            Text("This app is sideloaded. Deleting it, or letting its signing certificate expire and removing the app, can erase the wallet files stored in the app's sandbox on your iPhone. Your seed phrase is the only reliable way to recover your coins.")
                .font(.footnote)
        }.card(tint: Theme.warning.opacity(0.15))
    }

    private var builtWithCard: some View {
        VStack(spacing: 8) {
            Text("Built with Intellect ⚓️").font(.subheadline)
            Text("Electrum core\nPython\nlibsecp256k1\nSwiftUI").multilineTextAlignment(.center).font(.subheadline).padding(.top, 4)
        }.frame(maxWidth: .infinity).padding(18)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var diagnosticsCard: some View {
        VStack(spacing: 0) {
            diag("Electrum Core", about.str("electrum_version").map { "v\($0) · protocol \(about.str("protocol") ?? "")" } ?? "…", ok: !about.isEmpty)
            Divider().padding(.leading, 14)
            diag("Python Runtime", about.str("python") ?? "…", ok: !about.isEmpty)
            Divider().padding(.leading, 14)
            diag("libsecp256k1", about.str("libsecp256k1") ?? "…", ok: about.str("libsecp256k1") == "ok")
        }
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func diag(_ k: String, _ v: String, ok: Bool) -> some View {
        HStack { Text(k); Spacer(); Text(v).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
            Image(systemName: ok ? "checkmark.circle.fill" : "circle.dotted").foregroundStyle(ok ? Theme.positive : .secondary) }
            .font(.subheadline).padding(14)
    }

    private var listCard: some View {
        VStack(spacing: 0) {
            Link(destination: websiteURL) { listRow("globe", "electrum.org", color: Theme.accent) }.buttonStyle(.plain)
            Divider().padding(.leading, 66)
            Button { showLicense = true } label: { listRow("checkmark.shield", "MIT License", color: .primary, chevron: true) }.buttonStyle(.plain)
        }
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func listRow(_ icon: String, _ title: String, color: Color, chevron: Bool = true) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.title3).foregroundStyle(color).frame(width: 40, height: 40)
                .background(Color(UIColor.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))
            Text(title).font(.headline)
            Spacer()
            Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
        }.padding(14).contentShape(Rectangle())
    }
}

struct LicenseSheet: View {
    @Environment(\.dismiss) private var dismiss

    static let text = """
    The MIT License (MIT)

    Copyright (c) 2011-2024 The Electrum developers
    Copyright (c) 2011-2024 Thomas Voegtlin
    Copyright (c) 2025-2026 Toolsbrain (iOS port, SwiftUI front end and ios_bridge)

    Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

    The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
    """

    var body: some View {
        NavigationStack {
            ScrollView { Text(Self.text).font(.footnote).padding().textSelection(.enabled) }
                .navigationTitle("MIT License").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

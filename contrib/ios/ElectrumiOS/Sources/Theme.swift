import SwiftUI
import UIKit

/// Electrum-flavoured look that follows the system light/dark appearance.
enum Theme {
    static let accent = Color(red: 0.047, green: 0.518, blue: 0.945)      // Electrum blue
    static let positive = Color(red: 0.20, green: 0.70, blue: 0.40)
    static let negative = Color(red: 0.90, green: 0.27, blue: 0.24)
    static let warning = Color.orange
    static let background = Color(UIColor.systemGroupedBackground)
    static let card = Color(UIColor.secondarySystemGroupedBackground)
}

struct CardStyle: ViewModifier {
    var tint: Color? = nil
    func body(content: Content) -> some View {
        content
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background((tint ?? Theme.card), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}
extension View {
    func card(tint: Color? = nil) -> some View { modifier(CardStyle(tint: tint)) }
}

struct PillButton: View {
    let title: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(.subheadline.weight(.medium))
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Color(UIColor.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8))
        }.buttonStyle(.plain)
    }
}

struct StatusDot: View {
    let color: Color
    var body: some View { Circle().fill(color).frame(width: 9, height: 9) }
}

/// Wallet password field; only shown when the wallet actually has a password.
struct PasswordField: View {
    @EnvironmentObject var model: AppModel
    @Binding var text: String
    var title = "Wallet password"
    var body: some View {
        if model.hasPassword {
            SecureField(title, text: $text).textContentType(.password)
        }
    }
}

struct ErrorText: View {
    let message: String?
    var body: some View {
        if let message, !message.isEmpty {
            Text(message).font(.footnote).foregroundStyle(Theme.negative).textSelection(.enabled)
        }
    }
}

enum Clipboard {
    static func copy(_ s: String) { UIPasteboard.general.string = s }
    static func paste() -> String { UIPasteboard.general.string ?? "" }
}

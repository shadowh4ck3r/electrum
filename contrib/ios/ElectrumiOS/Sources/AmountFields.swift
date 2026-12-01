import SwiftUI

/// Two linked inputs: amount in the wallet's base unit and in fiat (when an exchange rate is available).
struct AmountFields: View {
    @EnvironmentObject var model: AppModel
    @Binding var amountText: String
    var placeholder = "Amount"
    @State private var fiatText = ""
    @FocusState private var fiatFocused: Bool

    var body: some View {
        HStack {
            TextField("\(placeholder) (\(model.unit))", text: $amountText)
                .keyboardType(.decimalPad)
                .onChange(of: amountText) { _ in if !fiatFocused { syncFiatFromAmount() } }
            if model.status.fiatEnabled, model.status.fiatRate != nil {
                Divider()
                TextField(model.status.fiatCcy, text: $fiatText)
                    .keyboardType(.decimalPad).focused($fiatFocused)
                    .multilineTextAlignment(.trailing)
                    .onChange(of: fiatText) { _ in if fiatFocused { syncAmountFromFiat() } }
            }
        }
        .onAppear { syncFiatFromAmount() }
    }

    private func syncFiatFromAmount() {
        guard let rate = model.status.fiatRate, rate > 0,
              let sat = Fmt.parseAmount(amountText, unit: model.unit), sat > 0 else { fiatText = ""; return }
        fiatText = String(format: "%.2f", Double(sat) / 1e8 * rate)
    }

    private func syncAmountFromFiat() {
        guard let rate = model.status.fiatRate, rate > 0,
              let f = Double(fiatText.replacingOccurrences(of: ",", with: ".")), f > 0 else { amountText = ""; return }
        let sat = Int((f / rate * 1e8).rounded())
        amountText = Fmt.amount(sat, unit: model.unit).replacingOccurrences(of: ",", with: "")
    }
}

import SwiftUI
import CoreImage.CIFilterBuiltins

struct QRCodeView: View {
    let text: String
    var body: some View {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        let ctx = CIContext()
        if let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
           let cg = ctx.createCGImage(out, from: out.extent) {
            Image(decorative: cg, scale: 1).interpolation(.none).resizable().scaledToFit()
        } else { Color.clear }
    }
}

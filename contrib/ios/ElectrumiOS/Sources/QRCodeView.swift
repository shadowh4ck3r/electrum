import SwiftUI
import CoreImage.CIFilterBuiltins

/// QR code rendered black-on-white with a white quiet zone, in light AND dark mode,
/// so phone cameras and hardware wallets can always scan it.
struct QRCodeView: View {
    let text: String

    private var qrImage: CGImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
        return CIContext().createCGImage(out, from: out.extent)
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white)
            if let cg = qrImage {
                Image(decorative: cg, scale: 1)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .padding(12)                 // quiet zone
            }
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

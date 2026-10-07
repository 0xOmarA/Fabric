internal import AppKit
internal import CoreImage
internal import Foundation
internal import SwiftUI

/// A QR code of a text or of exact bytes, drawn with CoreImage's generator (ES 1.4.3 device grant, EI 1.24 verification QR): crisp
/// black modules on white, scaled by whole pixels so no module blurs.
///
/// ```swift
/// QRCodeImage(text: prompt.verificationURIComplete, label: "Code to scan")
/// ```
struct QRCodeImage: View {
    /// The bytes the code carries.
    let payload: Data
    /// What a screen reader says about the image.
    let label: String

    /// A code carrying `text` as UTF-8.
    init(text: String, label: String) {
        payload = Data(text.utf8)
        self.label = label
    }

    /// A code carrying exactly `bytes`.
    init(bytes: [UInt8], label: String) {
        payload = Data(bytes)
        self.label = label
    }

    /// The quiet zone around the modules: four modules of ten pixels.
    private static let quietZone: CGFloat = 40

    /// The image, or the text itself when the generator fails.
    var body: some View {
        if let image = Self.image(for: payload) {
            Image(nsImage: image)
                .interpolation(.none)
                .resizable()
                .frame(width: 180, height: 180)
                .accessibilityLabel(label)
        } else {
            Text(label)
        }
    }

    /// The code of `payload` at ten pixels per module on a white ground with the four-module quiet zone scanners
    /// need (so it also scans in dark mode), or `nil` when it does not fit a code.
    static func image(for payload: Data) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else {
            return nil
        }
        filter.setValue(payload, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let modules = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)) else {
            return nil
        }
        let ground = CIImage(color: .white).cropped(to: modules.extent.insetBy(dx: -quietZone, dy: -quietZone))
        let representation = NSCIImageRep(ciImage: modules.composited(over: ground))
        let image = NSImage(size: representation.size)
        image.addRepresentation(representation)
        return image
    }
}

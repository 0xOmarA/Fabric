package import AppKit
internal import CoreImage
package import Foundation
package import SwiftUI

/// Geometry and encoder scale for device-grant and verification QR codes (DESIGN 3.22.8 and 3.14).
nonisolated package enum QRCodeMetrics {
    /// The verification image's displayed side.
    package static let verificationSide: CGFloat = 200
    /// The verification code and its visible white margin.
    package static let verificationCardSide: CGFloat = 232
    /// The sign-in plate's maximum side, including the space outside the image.
    package static let deviceGrantSide: CGFloat = 224
    /// The sign-in image's inset inside the plate.
    package static let imageInset: CGFloat = 12
    /// The sign-in plate's continuous corner radius.
    package static let radius: CGFloat = 12
    /// The edge visible in dark appearances.
    package static let edge: CGFloat = 1
    /// The whole-pixel scale of one generated QR module before display.
    package static let moduleScale: CGFloat = 10
    /// The four-module quiet zone required by readers.
    package static let quietZone: CGFloat = 4 * moduleScale
}

/// A verification code carrying bytes and the words VoiceOver reads.
package struct QRCodeImage: View {
    /// Bytes to encode, including arbitrary binary payloads.
    private let payload: Data
    /// The accessible description and fallback text.
    private let label: String

    /// The edge surrounding the white card.
    private let edge: Color

    /// Creates a code from the verification flow's exact bytes.
    package init(bytes: [UInt8], label: String, edge: Color = Color(nsColor: .separatorColor)) {
        payload = Data(bytes)
        self.label = label
        self.edge = edge
    }

    /// Displays a sharp image or the accessible description when the payload exceeds the encoder's capacity.
    package var body: some View {
        if let image = Self.image(for: payload) {
            Image(nsImage: image)
                .interpolation(.none)
                .resizable()
                .frame(width: QRCodeMetrics.verificationSide, height: QRCodeMetrics.verificationSide)
                .frame(width: QRCodeMetrics.verificationCardSide, height: QRCodeMetrics.verificationCardSide)
                .background(RoundedRectangle(cornerRadius: QRCodeMetrics.radius, style: .continuous).fill(.white))
                .overlay(RoundedRectangle(cornerRadius: QRCodeMetrics.radius, style: .continuous).strokeBorder(edge, lineWidth: QRCodeMetrics.edge))
                .accessibilityLabel(label)
        } else {
            Text(label)
        }
    }

    /// Encodes the exact payload with black modules and a white quiet zone in either appearance.
    package static func image(for payload: Data) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else {
            return nil
        }
        filter.setValue(payload, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        let scale = QRCodeMetrics.moduleScale
        guard let modules = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: scale, y: scale)) else {
            return nil
        }
        let quietZone = QRCodeMetrics.quietZone
        let ground = CIImage(color: .white).cropped(to: modules.extent.insetBy(dx: -quietZone, dy: -quietZone))
        let representation = NSCIImageRep(ciImage: modules.composited(over: ground))
        let image = NSImage(size: representation.size)
        image.addRepresentation(representation)
        return image
    }
}

/// The fitted QR plate used when signing in from another device.
package final class DeviceGrantCodeView: NSView {
    /// The one image accessible by the caller's description.
    package let code = NSImageView()
    /// The surface and optional edge appropriate to the current appearance.
    private let colours: (NSAppearance) -> (fill: NSColor, edge: NSColor?)

    /// Displays a device-grant payload without inspecting or opening its URL.
    package init(payload: Data, label: String, colours: @escaping (NSAppearance) -> (fill: NSColor, edge: NSColor?)) {
        self.colours = colours
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = QRCodeMetrics.radius
        layer?.cornerCurve = .continuous
        code.image = QRCodeImage.image(for: payload)
        code.imageScaling = .scaleProportionallyUpOrDown
        code.setAccessibilityLabel(label)
        code.cell?.setAccessibilityLabel(label)
        addSubview(code)
        applyColours()
    }

    /// Codes are created with an exact payload.
    package required init?(coder: NSCoder) { nil }

    /// Gives the page its preferred QR size and keeps it square when the column has less height.
    package func row(availableWidth: CGFloat) -> SetupRow {
        SetupRow(kind: .qrCode, height: min(QRCodeMetrics.deviceGrantSide, availableWidth), views: [self]) { frame in
            let side = min(frame.height, frame.width)
            self.frame = CGRect(x: (frame.midX - side / 2).rounded(), y: frame.minY, width: side, height: side)
        }
    }

    /// Centres the image with its quiet zone inside the outer plate.
    override package func layout() {
        super.layout()
        let inset = min(QRCodeMetrics.imageInset, min(bounds.width, bounds.height) / 2)
        code.frame = bounds.insetBy(dx: inset, dy: inset)
    }

    /// Updates the surrounding plate as the host appearance changes.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColours()
    }

    /// Resolves the edge and fill in the view's current appearance.
    private func applyColours() {
        let look = colours(effectiveAppearance)
        layer?.backgroundColor = look.fill.cgColor
        layer?.borderWidth = look.edge == nil ? 0 : QRCodeMetrics.edge
        layer?.borderColor = look.edge?.cgColor
    }
}

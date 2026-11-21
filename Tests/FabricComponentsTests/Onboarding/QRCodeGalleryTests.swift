import AppKit
import FabricComponents
import Foundation
import SwiftUI
import Testing

/// Verifies both QR placements without a browser, camera or window.
@MainActor
struct QRCodeGalleryTests {
    /// The device grant keeps a white quiet zone and at least the measured inset in both widths.
    @Test(arguments: [224.0, 160.0], ComponentGalleryAppearance.allCases)
    func deviceCodeKeepsItsQuietZoneAndAccessibility(side: Double, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let label = "Code to scan for example.org"
        let view = DeviceGrantCodeView(payload: Data("https://example.org/device".utf8), label: label) { native in
            let dark = native.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return (.white, dark ? .gray : nil)
        }

        // Act
        let pixels = ComponentGallery.bitmap(size: CGSize(width: side, height: side), appearance: appearance) { _ in view }
        let image = try #require(view.code.image)
        let imageData = try #require(image.tiffRepresentation)
        let encoded = try #require(NSBitmapImageRep(data: imageData))
        let quietZone = try #require(encoded.colorAt(x: 34, y: 34)?.usingColorSpace(.deviceRGB))

        // Assert
        #expect(pixels != nil)
        #expect(view.code.frame == CGRect(x: 12, y: 12, width: side - 24, height: side - 24))
        #expect(view.code.accessibilityLabel() == label)
        #expect(quietZone.redComponent > 0.98 && quietZone.greenComponent > 0.98 && quietZone.blueComponent > 0.98)
        #expect(image.size == CGSize(width: 350, height: 350))
    }

    /// Verification preserves its measured square, and an unencodable payload presents the accessible fallback.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func verificationCodeUsesTheMeasuredSideAndFallsBack(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let code = QRCodeImage(bytes: [0x00, 0x80, 0xFF], label: "Verification code")
        let oversized = Array(repeating: UInt8(0xFF), count: 4096)
        let fallback = QRCodeImage(bytes: oversized, label: "Verification code")
        let valid = NSHostingView(rootView: code)
        let failed = NSHostingView(rootView: fallback)
        let native = try #require(NSAppearance(named: appearance.appearance))
        valid.appearance = native
        failed.appearance = native

        // Act
        let validSize = valid.fittingSize
        let failedSize = failed.fittingSize
        let pixels = try #require(ComponentGallery.bitmap(size: validSize, appearance: appearance) { _ in valid })
        let margin = try #require(pixels.colorAt(x: 24, y: 232)?.usingColorSpace(.deviceRGB))

        // Assert
        #expect(validSize == CGSize(width: 232, height: 232))
        #expect(margin.redComponent > 0.98 && margin.greenComponent > 0.98 && margin.blueComponent > 0.98)
        #expect(QRCodeImage.image(for: Data(oversized)) == nil)
        #expect(failedSize.width > 0 && failedSize.height > 0 && failedSize.height < validSize.height)
    }
}

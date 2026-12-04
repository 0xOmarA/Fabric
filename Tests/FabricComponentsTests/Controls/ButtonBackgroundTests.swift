import AppKit
import FabricComponents
import SwiftUI
import Testing

/// The SwiftUI control mounts the same plate as the AppKit button and keeps its own hit target.
@MainActor
struct ButtonBackgroundTests {
    /// A translucent hover darkens the existing plate. Its edge and corner stay in the measured C69 bounds.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func overlayKeepsTheRestingPlateAndInsideEdge(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 80, height: 36)
        let geometry = SettingsButtonGeometry.text
        let resting = ButtonBackground(geometry: geometry, fill: .blue, outline: .green, outlineWidth: 1)
        let reached = ButtonBackground(
            geometry: geometry, fill: .blue, overlay: .white.withAlphaComponent(0.5), outline: .green, outlineWidth: 1)

        // Act
        let rest = try Self.bitmap(resting, size: size, appearance: appearance)
        let hover = try Self.bitmap(reached, size: size, appearance: appearance)
        let base = try Self.colour(rest, x: rest.pixelsWide / 2, y: rest.pixelsHigh / 2)
        let mixed = try Self.colour(hover, x: hover.pixelsWide / 2, y: hover.pixelsHigh / 2)
        let edge = try Self.colour(hover, x: hover.pixelsWide / 2, y: 0)
        let corner = try Self.colour(hover, x: 0, y: 0)

        // Assert
        #expect(base.redComponent < 0.05 && base.blueComponent > 0.95 && base.alphaComponent == 1)
        #expect(mixed.redComponent > 0.4 && mixed.redComponent < 0.6 && mixed.blueComponent > 0.95 && mixed.alphaComponent == 1)
        #expect(edge.greenComponent > 0.95 && edge.redComponent < 0.05 && edge.blueComponent < 0.05)
        #expect(corner.alphaComponent == 0 && hover.pixelsHigh == 72)
    }

    /// A clear icon paints no resting plate and its backing cannot intercept a click or join VoiceOver.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func clearIconBackgroundRemainsPassive(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 20, height: 20)
        let geometry = SettingsButtonGeometry.icon
        let view = ButtonBackgroundView(frame: CGRect(origin: .zero, size: size))
        let clear = ButtonBackground(geometry: geometry)
        let pressed = ButtonBackground(geometry: geometry, fill: .red)

        // Act
        view.show(clear)
        let rest = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in view })
        view.show(pressed)
        let active = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in view })
        let restInk = try Self.colour(rest, x: rest.pixelsWide / 2, y: rest.pixelsHigh / 2)
        let pressInk = try Self.colour(active, x: active.pixelsWide / 2, y: active.pixelsHigh / 2)

        // Assert
        #expect(restInk.alphaComponent == 0 && pressInk.redComponent > 0.95 && pressInk.alphaComponent == 1)
        #expect(view.layer?.cornerRadius == IconButtonShape.header.radius && view.hitTest(CGPoint(x: 10, y: 10)) == nil)
        #expect(!view.isAccessibilityElement())
    }

    /// Renders the AppKit backing from the SwiftUI background where Preferences mounts it.
    private static func bitmap(_ face: ButtonBackground, size: CGSize, appearance: ComponentGalleryAppearance) throws -> NSBitmapImageRep {
        try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in
            NSHostingView(rootView: Color.clear.frame(width: size.width, height: size.height).background(face))
        })
    }

    /// Converts one tagged pixel into the same RGB space across appearances.
    private static func colour(_ bitmap: NSBitmapImageRep, x: Int, y: Int) throws -> NSColor {
        try #require(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
    }
}

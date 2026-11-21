import AppKit
import FabricComponents
import Testing

/// The pane and field paint the same background at the same window point.
@MainActor
struct WindowFieldSurfaceTests {
    /// Translating by the pane's origin aligns the field behind and outside the wash's clip.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func sidebarWashUsesTheSameWindowCoordinatesAsTheField(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let window = CGRect(x: 0, y: 0, width: 40, height: 30)
        let pane = CGRect(x: 10, y: 6, width: 24, height: 14)
        let greenArea = CGRect(x: 16, y: 6, width: 8, height: 14)
        let field = WindowFieldSurface(opaque: true)
        let wash = WindowFieldSurface(opaque: false)
        let red = NSColor.red.cgColor
        let green = NSColor.green.cgColor
        let blue = NSColor.blue.cgColor
        let paint: @MainActor @Sendable (CGContext, CGRect?) -> Void = { context, _ in
            context.setFillColor(red)
            context.fill(window)
            context.setFillColor(blue)
            context.fill(CGRect(x: 24, y: 0, width: 16, height: 30))
        }
        let washClip = CGMutablePath()
        washClip.addRect(greenArea)
        field.artwork = { WindowFieldArtwork(background: paint) }
        wash.artwork = {
            WindowFieldArtwork(background: paint, pane: WindowFieldPane(frame: pane, clip: washClip, rim: nil) {
                context, frame, clip in
                context.addPath(clip)
                context.clip()
                context.setFillColor(green)
                context.fill(frame)
            })
        }

        // Act
        let fieldImage = try #require(ComponentGallery.bitmap(size: window.size, appearance: appearance) { _ in field })
        let paneImage = try #require(ComponentGallery.bitmap(size: pane.size, appearance: appearance) { _ in wash })
        let fields = try [12, 20, 30].map { try Self.pixel(fieldImage, at: $0) }
        let paneColours = try [2, 10, 20].map { try Self.pixel(paneImage, at: $0) }

        // Assert
        #expect(fields == [[1, 0, 0], [1, 0, 0], [0, 0, 1]])
        #expect(paneColours == [[1, 0, 0], [0, 1, 0], [0, 0, 1]])
        #expect(field.isOpaque && !wash.isOpaque && !wash.allowsVibrancy)
        #expect(field.drawCount > 0 && wash.drawCount > 0)
    }

    /// The sidebar rim appears on its exposed edge and follows the reading direction.
    @Test(arguments: ComponentGalleryAppearance.allCases, [false, true])
    func sidebarRimFollowsTheExposedEdge(appearance: ComponentGalleryAppearance, leftToRight: Bool) throws {
        // Arrange
        let pane = CGRect(x: 0, y: 0, width: 24, height: 16)
        let wash = WindowFieldSurface(opaque: false)
        let blue = NSColor.blue.cgColor
        let rim = WindowFieldRim(leftToRight: leftToRight, radius: 3, width: 2, colour: NSColor.red.cgColor)
        let clip = CGMutablePath()
        clip.addRect(pane)
        let foreground = WindowFieldPane(frame: pane, clip: clip, rim: rim) { _, _, _ in }
        wash.artwork = {
            WindowFieldArtwork(
                background: { context, _ in
                    context.setFillColor(blue)
                    context.fill(pane)
                }, pane: foreground)
        }

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: pane.size, appearance: appearance) { _ in wash })
        let left = try Self.pixel(bitmap, at: 1)
        let right = try Self.pixel(bitmap, at: 23)

        // Assert
        #expect(left == (leftToRight ? [1, 0, 0] : [0, 0, 1]))
        #expect(right == (leftToRight ? [0, 0, 1] : [1, 0, 0]))
    }

    /// Reads the three channels away from either clipped edge.
    private static func pixel(_ image: NSBitmapImageRep, at x: Int) throws -> [CGFloat] {
        let colour = try #require(image.colorAt(x: 2 * x, y: image.pixelsHigh / 2)?.usingColorSpace(.sRGB))
        return [colour.redComponent.rounded(), colour.greenComponent.rounded(), colour.blueComponent.rounded()]
    }
}

import AppKit
import FabricComponents
import SwiftUI
import Testing

/// The profile photo crop shows the open hand over its picture, which can be dragged, and lets clicks through to the
/// picture's drag (B-99).
@MainActor
struct ProfilePhotoCropCursorTests {
    /// The crop draws a cursor area with the open hand that takes no click.
    @Test func thePictureShowsTheOpenHand() throws {
        // Arrange
        let bitmap = try #require(ComponentGallery.blankBitmap(pixelsWide: 8, pixelsHigh: 8))
        let image = try #require(bitmap.cgImage)
        let crops = ProfilePhotoCropCopy(position: "Photo position", zoom: "Zoom", up: "Up", down: "Down", left: "Left", right: "Right")
        let crop = ProfilePhotoCropEditor(image: image, size: CGSize(width: 240, height: 200), offset: .zero, zoom: .constant(1), zooms: 1...4, copy: crops) { _ in }
        let host = NSHostingView(rootView: crop)
        host.frame = CGRect(x: 0, y: 0, width: 270, height: 232)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        defer { window.close() }

        // Act
        let areas = Self.views(in: host).compactMap { $0 as? CropDragCursorView }

        // Assert
        #expect(areas.count == 1)
        #expect(areas.first?.cursor == NSCursor.openHand)
        #expect(areas.first.map { $0.hitTest(NSPoint(x: $0.bounds.midX, y: $0.bounds.midY)) == nil } == true)
        #expect((areas.first?.bounds.width ?? 0) > 100, "\(String(describing: areas.first?.bounds))")
    }

    /// Every view under `root`.
    static func views(in root: NSView) -> [NSView] {
        root.subviews.flatMap { [$0] + views(in: $0) }
    }
}

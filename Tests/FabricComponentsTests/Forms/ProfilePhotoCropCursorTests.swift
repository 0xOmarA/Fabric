import AppKit
import FabricComponents
import SwiftUI
import Testing

/// The profile photo crop shows the open hand over its picture and the closed hand while the picture is dragged, from
/// its own tracking events (B-99): a cursor rect under the SwiftUI host left the arrow in the window.
@MainActor
struct ProfilePhotoCropCursorTests {
    /// Mistake: the stock arrow over the draggable picture (B-99): the crop's own tracking region shows the open hand
    /// when the pointer comes over the picture and the arrow once it leaves, and takes no click, so the drag reaches
    /// the picture.
    @Test func thePictureShowsTheOpenHandFromItsTrackingRegion() throws {
        // Arrange
        let bitmap = try #require(ComponentGallery.blankBitmap(pixelsWide: 8, pixelsHigh: 8))
        let image = try #require(bitmap.cgImage)
        let crops = ProfilePhotoCropCopy(position: "Photo position", zoom: "Zoom", up: "Up", down: "Down", left: "Left", right: "Right")
        let recorder = CropCursor()
        var shown: [NSCursor] = []
        recorder.show = { shown.append($0) }
        let crop = ProfilePhotoCropEditor(image: image, size: CGSize(width: 240, height: 200), offset: .zero, zoom: .constant(1), zooms: 1...4, copy: crops) { _ in }
        let host = NSHostingView(rootView: crop.environment(\.cropCursor, recorder))
        host.frame = CGRect(x: 0, y: 0, width: 270, height: 260)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        defer { window.close() }
        let region = try #require(Self.views(in: host).compactMap { $0 as? ControlHoverView }.first)
        let centre = NSPoint(x: region.bounds.midX, y: region.bounds.midY)

        // Act
        region.follow(at: centre)
        let over = shown
        region.follow(at: NSPoint(x: region.bounds.maxX + 40, y: region.bounds.midY))

        // Assert
        #expect(over == [.openHand])
        #expect(shown == [.openHand, .arrow])
        #expect(region.hitTest(centre) == nil)
        #expect(region.bounds.width > 100, "\(region.bounds)")
    }

    /// Mistake: no closed hand while the picture is dragged (B-99): the drag's first point shows the closed hand, its
    /// later points show nothing more, a pointer leaving mid-drag keeps it, and the drag's end shows the open hand over
    /// the picture or the arrow off it. (SwiftUI's drag cannot be posted from a test process, so the crop's cursor is
    /// driven as its gesture drives it.)
    @Test func aDragShowsTheClosedHandUntilItEnds() {
        // Arrange
        let cursor = CropCursor()
        var shown: [NSCursor] = []
        cursor.show = { shown.append($0) }

        // Act
        cursor.pointer(over: true)
        cursor.dragMoved()
        cursor.dragMoved()
        cursor.dragEnded()
        let endedOver = shown
        cursor.dragMoved()
        cursor.pointer(over: false)
        cursor.dragEnded()

        // Assert
        #expect(endedOver == [.openHand, .closedHand, .openHand])
        #expect(shown == [.openHand, .closedHand, .openHand, .closedHand, .arrow])
    }

    /// Every view under `root`.
    static func views(in root: NSView) -> [NSView] {
        root.subviews.flatMap { [$0] + views(in: $0) }
    }
}

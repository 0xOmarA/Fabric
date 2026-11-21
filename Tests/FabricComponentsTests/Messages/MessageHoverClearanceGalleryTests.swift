import AppKit
import FabricComponents
import Testing

/// The full and compact hover strips stay outside the text they would cover.
@MainActor
struct MessageHoverClearanceGalleryTests {
    /// A narrow transcript still shows More without refracting the preceding message or the current time.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func aNarrowHoverStripMovesOffBothLines(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let viewport = CGRect(x: 0, y: 0, width: 456, height: 244)
        let previous = CGRect(x: 64, y: 132, width: 320, height: 22)
        let timestamp = CGRect(x: 160, y: 168, width: 42, height: 15)
        let preferred = CGRect(x: 165, y: 134, width: 273, height: 40)

        // Act
        let placed = try #require(MessageHoverClearance.place(preferred: preferred, compactWidth: 40, viewport: viewport, ink: [previous, timestamp], textGap: 8))
        let image = try #require(ComponentGallery.bitmap(size: viewport.size, appearance: appearance) { _ in
            let host = NSView()
            host.addSubview(Self.label("A complete line of the preceding message", frame: previous, in: viewport.height))
            host.addSubview(Self.label("9:40 AM", frame: timestamp, in: viewport.height))
            let more = NSButton(title: "…", target: nil, action: nil)
            more.frame = Self.rect(placed.frame, in: viewport.height)
            host.addSubview(more)
            return host
        })

        // Assert
        #expect(preferred.intersects(previous) && preferred.intersects(timestamp))
        #expect(placed.compact && placed.frame == CGRect(x: 398, y: 134, width: 40, height: 40))
        #expect(placed.frame.minX - previous.maxX >= 8)
        #expect(image.pixelsWide == 912)
    }

    /// A full strip can still move to an open side and keeps its original native size.
    @Test func aFullStripUsesTheNearbyClearLane() throws {
        // Arrange
        let viewport = CGRect(x: 0, y: 0, width: 800, height: 220)
        let preferred = CGRect(x: 509, y: 58, width: 273, height: 40)
        let trailing = CGRect(x: 650, y: 76, width: 130, height: 20)

        // Act
        let placed = try #require(MessageHoverClearance.place(preferred: preferred, compactWidth: 40, viewport: viewport, ink: [trailing], textGap: 8))

        // Assert
        #expect(!placed.compact && placed.frame.size == preferred.size)
        #expect(placed.frame.maxX == trailing.minX - 8)
    }

    /// Shows a gallery label at the measured rectangle.
    private static func label(_ title: String, frame: CGRect, in height: CGFloat) -> NSTextField {
        let view = NSTextField(labelWithString: title)
        view.frame = rect(frame, in: height)
        return view
    }

    /// Converts measured top-down rows into the offscreen AppKit fixture.
    private static func rect(_ measured: CGRect, in height: CGFloat) -> CGRect {
        CGRect(x: measured.minX, y: height - measured.maxY, width: measured.width, height: measured.height)
    }
}

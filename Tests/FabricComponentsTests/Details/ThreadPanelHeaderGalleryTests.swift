import AppKit
import FabricComponents
import Testing

/// The thread header keeps its link and trailing controls in their measured slots.
@MainActor
struct ThreadPanelHeaderGalleryTests {
    /// A narrow panel hides the room and lock together and keeps the two native actions apart.
    @Test(arguments: [112.0, 330.0, 520.0], ComponentGalleryAppearance.allCases)
    func roomLinkAndCloseShareTheTitleRow(width: Double, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let heading = NSTextField(labelWithString: "Thread")
        let room = NSButton(title: "Design review", target: nil, action: nil)
        let lock = NSImageView()
        let more = NSButton()
        let close = NSButton()
        let metrics = ThreadPanelHeaderMetrics(titleRow: 50, leading: 18, trailing: 11, buttonSide: 28)
        let header = ThreadPanelHeader(metrics: metrics, heading: heading, room: room, lock: lock, more: more, close: close)
        let size = CGSize(width: width, height: 51)

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in
            header.frame.size = size
            header.layoutHeader(titleInkEnd: 48, roomInkStart: 0, showsLock: true)
            return header
        })

        // Assert
        #expect(bitmap.pixelsHigh == 102)
        #expect(close.frame == CGRect(x: width - 39, y: 11, width: 28, height: 28))
        #expect(close.frame.minX - more.frame.maxX == 8)
        #expect(heading.frame.minX == 18)
        #expect(lock.isHidden == (width == 112))
        #expect(room.isHidden == lock.isHidden)
        if !room.isHidden {
            #expect(room.frame.minX - lock.frame.maxX == 4)
            #expect(room.frame.maxX <= more.frame.minX - 8)
            let baseline = heading.frame.minY + heading.firstBaselineOffsetFromTop
            #expect(abs(room.frame.minY + room.firstBaselineOffsetFromTop - baseline) <= 0.5)
        }
    }
}

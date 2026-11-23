import AppKit
import FabricComponents
import Testing

/// The trailing card fits inside the supplied split in each of its placements.
@MainActor
struct RightCardPlacementGalleryTests {
    /// A 472 or 760 pt window stacks; the two cards share only when their minima and inset fit.
    @Test func itSwitchesToSideBySideOnlyWhenTheTwoPanesFit() {
        // Arrange
        let narrow = RightCardPlacement(conversationMinimum: 400, cardMinimum: 320, gutter: 0)
        let floating = RightCardPlacement(conversationMinimum: 400, cardMinimum: 320, gutter: 4)

        // Act
        let minimumWindow = narrow.fitsBesideConversation(in: 400, preceding: 0)
        let invitationWindow = narrow.fitsBesideConversation(in: 688, preceding: 0)
        let narrowerThanBoth = floating.fitsBesideConversation(in: 723, preceding: 0)
        let bothFits = floating.fitsBesideConversation(in: 724, preceding: 0)
        let withSidebar = floating.fitsBesideConversation(in: 924, preceding: 200)
        let sidebarNeedsItsOwnSpace = floating.fitsBesideConversation(in: 923, preceding: 200)

        // Assert
        #expect(!minimumWindow && !invitationWindow && !narrowerThanBoth)
        #expect(bothFits && withSidebar && !sidebarNeedsItsOwnSpace)
    }

    /// Draws the two narrow splits and the first one where their cards fit side by side.
    @Test func theCardFitsTheExistingWindow() throws {
        // Arrange
        let widths: [CGFloat] = [400, 688, 724]

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: 410, height: 180), appearance: .light) { _ in
            RightCardPlacementSample(widths: widths)
        })
        try FrameGalleryPicture.write(bitmap, named: "right-card-placement")

        // Assert
        #expect(bitmap.colorAt(x: 32, y: 40)?.alphaComponent == 1)
        #expect(bitmap.colorAt(x: 800, y: 40)?.alphaComponent == 0)
    }
}

/// Schematic of the split's actual fit calculation, at half scale with the rail alongside.
@MainActor
private final class RightCardPlacementSample: NSView {
    /// The split widths for the gallery rows.
    let widths: [CGFloat]

    /// Creates the three gallery rows.
    init(widths: [CGFloat]) {
        self.widths = widths
        super.init(frame: .zero)
    }

    /// The gallery creates this view in code.
    required init?(coder: NSCoder) { nil }

    /// Draws the fixed window outline, rail, and its fitted cards.
    override func draw(_ dirtyRect: NSRect) {
        for (index, width) in widths.enumerated() {
            let y = 120 - CGFloat(index) * 54
            let rail: CGFloat = 36
            let window = CGRect(x: 6, y: y, width: rail + width / 2, height: 46)
            NSColor.windowBackgroundColor.setFill()
            NSBezierPath(roundedRect: window, xRadius: 6, yRadius: 6).fill()
            NSColor.systemPurple.setFill()
            CGRect(x: window.minX + 8, y: y + 5, width: 22, height: 36).fill()
            let placement = RightCardPlacement(conversationMinimum: 400, cardMinimum: 320, gutter: 4)
            let fits = placement.fitsBesideConversation(in: width, preceding: 0)
            if fits {
                NSColor.systemGray.setFill()
                CGRect(x: window.minX + rail, y: y + 5, width: 200, height: 36).fill()
            }
            NSColor.systemBlue.setFill()
            let left = window.minX + rail + (fits ? 200 : 0)
            CGRect(x: left, y: y + 5, width: window.maxX - left - 2, height: 36).fill()
        }
    }
}

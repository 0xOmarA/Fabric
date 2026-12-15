import AppKit
import FabricComponents
import FabricCore
import FabricUI
import Testing

/// The right card's headers as Slack's thread pane heads it (DESIGN.md 3.7.1's note, C54): a title row with no rule
/// under it, and "Thread" alone in it, since Slack names no conversation there while the thread's own shows beside it.
@MainActor
struct SideHeaderTests {
    /// The thread header for `kind`, 420 pt wide in light on a white card, drawn at 2x.
    static func thread(_ kind: ThreadRoomKind, name: String = "design-review") throws -> (ThreadCardHeader, PixelGrid) {
        let host = SurfaceHost(colour: SRGBValue(hex: 0xFFFFFF), size: CGSize(width: 420, height: ThreadCardHeader.height))
        host.appearance = NSAppearance(named: .aqua)
        let header = ThreadCardHeader()
        header.frame = host.bounds
        host.addSubview(header)
        header.show(ThreadCardContent(room: try RoomId("!r:example.org"), root: try EventId("$root"), roomName: name, kind: kind, notEncrypted: false, repliesWords: "4 replies"))
        header.layoutSubtreeIfNeeded()
        return (header, try PixelGrid(GalleryRenderer.bitmap(of: host)))
    }

    /// Both headers end with a blank point. Sample the actual bottom edge at 2x.
    /// The thread header is a point shorter than the conversation title row.
    static func markedRowsUnderTheTitle(_ grid: PixelGrid) -> [Int] {
        (0..<grid.height).suffix(2).filter { row in
            (0..<grid.width).contains { grid[x: $0, y: row].hex != 0xFFFFFF }
        }
    }

    /// Whatever the thread's room, the header draws "Thread" alone before its buttons, in 15 pt as Slack's thread pane
    /// header does, and nothing under the title row: Slack's thread pane has no rule there. The room is the header's
    /// VoiceOver value, and none while its name is not read.
    @Test(arguments: [ThreadRoomKind.channel, .privateRoom, .directMessage, .unknown])
    func threadHeaderDrawsTheTitleAloneWithNoRule(kind: ThreadRoomKind) throws {
        // Arrange
        let leading = FabricMetric[.headerLeading]

        // Act
        let (header, grid) = try Self.thread(kind)
        let runs = HeaderInkTests.inkRuns(grid, rows: 10...40, from: leading - 4, to: header.more.frame.minX - 1, gap: 2.5)
        let (unnamed, _) = try Self.thread(kind, name: "")

        // Assert
        #expect(runs.count == 1 && runs.allSatisfy { $0.upperBound <= header.title.frame.maxX + 0.5 }, "\(runs) \(header.title.frame)")
        #expect(header.title.font?.pointSize == 15)
        #expect(header.accessibilityValue() as? String == "design-review")
        #expect(unnamed.accessibilityValue() == nil)
        #expect(Self.markedRowsUnderTheTitle(grid).isEmpty, "a rule under the title row")
    }

    /// ⋮ and close sit as Slack's thread pane header sets its two 28 pt buttons: close 12 pt from the trailing edge, ⋮
    /// 4 pt before it, both centred in the title row; and a thread in a one-to-one conversation gives its reply box no
    /// glyph, as Slack never puts a padlock on a DM.
    @Test func threadHeaderSetsItsButtonsAsSlacksDoes() throws {
        // Arrange
        let subject = ThreadCardContent(
            room: try RoomId("!r:example.org"), root: try EventId("$root"), roomName: "Ava Chen", kind: .directMessage, notEncrypted: false,
            repliesWords: "4 replies")

        // Act
        let (header, _) = try Self.thread(.channel)
        let top = ((ThreadCardHeader.titleRow - 28) / 2).rounded()

        // Assert
        #expect(header.close.frame == CGRect(x: 420 - 12 - 28, y: top, width: 28, height: 28))
        #expect(header.more.frame == CGRect(x: 420 - 12 - 28 - 4 - 28, y: top, width: 28, height: 28))
        #expect(subject.composerSubject.glyph == nil)
    }

    /// The right card's own header draws nothing under its title row either.
    @Test func sideCardHeaderDrawsNoRule() throws {
        // Arrange
        let host = SurfaceHost(colour: SRGBValue(hex: 0xFFFFFF), size: CGSize(width: 420, height: ConversationHeaderView.titleOnlyHeight))
        host.appearance = NSAppearance(named: .aqua)
        let header = SideCardController.makeDefaultHeader()
        header.frame = host.bounds
        host.addSubview(header)

        // Act
        header.show(title: "Profile")
        header.layoutSubtreeIfNeeded()
        let grid = try PixelGrid(GalleryRenderer.bitmap(of: host))

        // Assert
        #expect(Self.markedRowsUnderTheTitle(grid).isEmpty, "a rule under the title row")
        #expect(header.subviews.allSatisfy { $0.frame.maxY <= ConversationHeaderView.titleRow })
    }
}

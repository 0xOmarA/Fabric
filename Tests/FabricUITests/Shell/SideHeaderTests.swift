import AppKit
import FabricComponents
import FabricCore
import FabricUI
import Testing

/// The right card's headers as Slack's thread pane heads it (DESIGN.md 3.7.1's note, C54; threads/002, /006, /009): a
/// title row with no rule under it, and the thread's room after "Thread" on its baseline.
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

    /// The rows of `grid` under the title row that hold anything but the white card.
    static func markedRowsUnderTheTitle(_ grid: PixelGrid) -> [Int] {
        (Int(ConversationHeaderView.titleRow * 2)..<grid.height).filter { row in
            (0..<grid.width).contains { grid[x: $0, y: row].hex != 0xFFFFFF }
        }
    }

    /// The thread header names the thread's room after the title as threads/009 does: "# design-review" in 13 pt
    /// `headerSecondary`, its ink 11 pt after the title's, on the title's baseline; a private room shows Slack's padlock
    /// and the name. Nothing is drawn under the title row: Slack's thread pane has no rule there. The ink runs read are
    /// "Thread", "#" and "design-review".
    @Test func threadHeaderNamesItsRoomAfterTheTitleWithNoRule() throws {
        // Arrange
        let leading = FabricMetric[.headerLeading]

        // Act
        let (channel, grid) = try Self.thread(.channel)
        let runs = HeaderInkTests.inkRuns(grid, rows: 10...40, from: leading - 4, to: 300, gap: 2.5)
        let (lock, _) = try Self.thread(.privateRoom)
        var colour: UInt32?
        channel.effectiveAppearance.performAsCurrentDrawingAppearance {
            let ink = (try? AttributedString(channel.room.attributedTitle, including: \.appKit))?.runs.first?.appKit.foregroundColor
            colour = ink?.usingColorSpace(.sRGB).map { SRGBValue(red: $0.redComponent, green: $0.greenComponent, blue: $0.blueComponent).hex }
        }
        let titleBaseline = channel.title.frame.minY + channel.title.firstBaselineOffsetFromTop
        let roomBaseline = channel.room.frame.minY + channel.room.firstBaselineOffsetFromTop

        // Assert
        try #require(runs.count >= 3, "\(runs)")
        #expect(abs((runs[1].lowerBound - runs[0].upperBound) - 11) <= 0.75, "\(runs)")
        #expect(channel.room.title == "# design-review" && channel.room.titleFont.pointSize == 13)
        #expect(colour == 0x616061)
        #expect(abs(roomBaseline - titleBaseline) <= 0.5)
        #expect(lock.room.title == "design-review" && !lock.roomMark.isHidden && channel.roomMark.isHidden)
        #expect(lock.roomMark.frame.minX >= lock.title.frame.maxX && lock.room.frame.minX >= lock.roomMark.frame.maxX)
        #expect(Self.markedRowsUnderTheTitle(grid).isEmpty, "a rule under the title row")
    }

    /// A thread in a one-to-one conversation names the person alone, as Slack's thread pane never puts a padlock on a
    /// DM, and its reply box has no glyph either; before the room's facts are read (no name, its kind not known) the
    /// header shows nothing after "Thread", membership mark included, and a private room whose name is not read yet shows no
    /// lone membership mark.
    @Test func threadHeaderPutsNoMembershipMarkOnADirectMessageOrAnUnnamedRoom() throws {
        // Arrange
        let leading = FabricMetric[.headerLeading]

        // Act
        let (direct, directGrid) = try Self.thread(.directMessage, name: "Ava Chen")
        let directRuns = HeaderInkTests.inkRuns(directGrid, rows: 10...40, from: leading - 4, to: 300, gap: 2.5)
        let (unknown, unknownGrid) = try Self.thread(.unknown, name: "")
        let unknownRuns = HeaderInkTests.inkRuns(unknownGrid, rows: 10...40, from: leading - 4, to: 300, gap: 2.5)
        let (unnamed, _) = try Self.thread(.privateRoom, name: "")
        let (unnamedChannel, _) = try Self.thread(.channel, name: "")
        let titleInkEnd = unknown.title.frame.maxX
        let subject = ThreadCardContent(
            room: try RoomId("!r:example.org"), root: try EventId("$root"), roomName: "Ava Chen", kind: .directMessage, notEncrypted: false,
            repliesWords: "4 replies")

        // Assert
        #expect(direct.roomMark.isHidden && direct.room.title == "Ava Chen")
        #expect(directRuns.count >= 2 && directRuns[1].lowerBound >= direct.room.frame.minX - 0.5, "\(directRuns) \(direct.room.frame)")
        #expect(unknown.roomMark.isHidden && unknown.room.title.isEmpty)
        #expect(unknownRuns.allSatisfy { $0.upperBound <= titleInkEnd + 0.5 }, "\(unknownRuns)")
        #expect(unnamed.roomMark.isHidden)
        #expect(unnamedChannel.room.title.isEmpty)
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

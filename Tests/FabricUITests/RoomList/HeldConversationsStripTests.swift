import AppKit
import FabricRuntime
import FabricStrings
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// The rows at the conversation list's top for new conversations and rooms held for want of a connection (DESIGN 3.12.3):
/// one per held item, under the header and over the list, which moves down by their height. A held message's words open
/// it and its Delete drops it; a held room's words are plain, with Create Now and Delete. Every control lies inside its
/// row, the words end before the controls, and with nothing held the list starts under the header again.
@MainActor
@Suite struct HeldConversationsStripTests {
    /// A held message and a held room show two rows under the header, top first, and the list starts under them; each
    /// control answers with its own row's index.
    @Test func heldRowsShowOverTheListAndEachControlAnswersForItsRow() throws {
        // Arrange
        let list = Self.list()
        let bare = list.listFrame
        var opened: [Int] = []
        var created: [Int] = []
        var deleted: [Int] = []
        list.heldStrip.onOpen = { opened.append($0) }
        list.heldStrip.onCreateNow = { created.append($0) }
        list.heldStrip.onDelete = { deleted.append($0) }

        // Act
        list.showHeld([.message(names: "@first:example.org"), .room(name: "Design")])
        list.view.layoutSubtreeIfNeeded()
        let rows = list.heldStrip.rows
        let strip = list.heldStrip.frame
        let shifted = list.listFrame
        let first = try checked(0, of: rows, "the strip's rows")
        let second = try checked(1, of: rows, "the strip's rows")
        first.open?.performClick(nil)
        second.createNow?.performClick(nil)
        second.delete.performClick(nil)
        first.delete.performClick(nil)

        // Assert
        #expect(rows.map(\.content.title) == ["Not sent: a message to \u{2068}@first:example.org\u{2069}", "Not created: the room “\u{2068}Design\u{2069}”"])
        #expect(rows.map { $0.open != nil } == [true, false])
        #expect(rows.map { $0.createNow?.title } == [nil, "Create Now"])
        #expect(rows.map(\.delete.title) == ["Delete", "Delete"])
        #expect(rows.map { $0.delete.accessibilityLabel() } == ["Delete the message to \u{2068}@first:example.org\u{2069}", "Delete the room that was not created"])
        #expect(strip.height == 56)
        #expect(strip.maxY == bare.maxY)
        #expect(shifted.maxY == strip.minY)
        #expect(shifted.minY == bare.minY)
        #expect(list.heldStrip.convert(first.words.bounds, from: first.words).minY > list.heldStrip.convert(second.words.bounds, from: second.words).minY)
        for row in rows {
            let controls = [row.createNow, row.delete].compactMap { $0 }
            #expect(controls.allSatisfy { list.heldStrip.bounds.contains(list.heldStrip.convert($0.bounds, from: $0)) })
            #expect(controls.allSatisfy { row.words.frame.maxX <= $0.frame.minX })
        }
        #expect(opened == [0])
        #expect(created == [1])
        #expect(deleted == [1, 0])
    }

    /// Pressing the second held message opens that conversation.
    @Test func pressingTheSecondHeldMessageOpensItsConversation() throws {
        // Arrange
        let list = Self.list()
        var opened: [Int] = []
        list.heldStrip.onOpen = { opened.append($0) }
        list.showHeld([.message(names: "@first:example.org"), .message(names: "@second:example.org")])

        // Act
        list.view.layoutSubtreeIfNeeded()
        let rows = list.heldStrip.rows
        let first = try checked(0, of: rows, "the strip's rows")
        let second = try checked(1, of: rows, "the strip's rows")
        second.open?.performClick(nil)

        // Assert
        #expect(rows.map(\.content.title) == [
            "Not sent: a message to \u{2068}@first:example.org\u{2069}",
            "Not sent: a message to \u{2068}@second:example.org\u{2069}",
        ])
        #expect(list.heldStrip.convert(first.words.bounds, from: first.words).minY > list.heldStrip.convert(second.words.bounds, from: second.words).minY)
        #expect(opened == [1])
    }

    /// When the held items are gone (opened, created or deleted), the rows go and the list starts under the header again.
    @Test func theListReturnsUnderTheHeaderWhenNothingIsHeld() {
        // Arrange
        let list = Self.list()
        let bare = list.listFrame
        list.showHeld([.message(names: "@first:example.org"), .room(name: "")])

        // Act
        list.showHeld([])

        // Assert
        #expect(list.heldStrip.rows.isEmpty)
        #expect(list.heldStrip.subviews.isEmpty)
        #expect(list.listFrame == bare)
    }

    /// A list pane 280 pt wide and 600 pt tall, laid out.
    static func list() -> RoomListViewController {
        let list = RoomListViewController(
            environment: RoomListEnvironment(
                scheduler: FrameScheduler(source: HandFrameSource()), clock: TimeSourceInstantClock(ManualTimeSource().timeSource), poster: RecordingPoster(),
                locale: Locale(identifier: "en_US_POSIX"), density: .compact, avatars: RecordingRoomAvatars(), open: { _, _ in }))
        list.view.frame = NSRect(x: 0, y: 0, width: 280, height: 600)
        list.view.layoutSubtreeIfNeeded()
        list.showHeld([])
        return list
    }
}

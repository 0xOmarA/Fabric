import AppKit
import FabricRuntime
import FabricStrings
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// The rows at the conversation list's top for new conversations held for want of a connection (DESIGN 3.12.3): one per
/// held conversation, named by its people, under the header and over the list, which moves down by their height; a press
/// on a row answers with that row's index, and with nothing held the list starts under the header again.
@MainActor
@Suite struct HeldConversationsStripTests {
    /// Two held conversations show two rows under the header, top first, and the list starts under them; pressing the
    /// second row opens the second conversation.
    @Test func heldConversationsShowAsRowsOverTheListAndOpenOnAPress() throws {
        // Arrange
        let list = Self.list()
        let bare = list.listFrame
        var opened: [Int] = []
        list.heldStrip.onOpen = { index in opened.append(index) }

        // Act
        list.showHeld(["Ava Chen", "Bob and Carol"])
        list.view.layoutSubtreeIfNeeded()
        let titles = list.heldStrip.buttons.map(\.title)
        let strip = list.heldStrip.frame
        let rows = list.heldStrip.buttons.map(\.frame)
        let shifted = list.listFrame
        list.heldStrip.buttons[1].performClick(nil)

        // Assert
        #expect(titles == ["Not sent: a message to \u{2068}Ava Chen\u{2069}", "Not sent: a message to \u{2068}Bob and Carol\u{2069}"])
        #expect(strip.height == 56)
        #expect(strip.maxY == bare.maxY)
        #expect(shifted.maxY == strip.minY)
        #expect(shifted.minY == bare.minY)
        #expect(try rows.count == 2 && checked(0, of: rows, "the strip's rows").minY > checked(1, of: rows, "the strip's rows").minY)
        #expect(opened == [1])
    }

    /// When the held conversations are gone (opened or deleted), the rows go and the list starts under the header again.
    @Test func theListReturnsUnderTheHeaderWhenNothingIsHeld() {
        // Arrange
        let list = Self.list()
        let bare = list.listFrame
        list.showHeld(["Ava Chen"])

        // Act
        list.showHeld([])

        // Assert
        #expect(list.heldStrip.buttons.isEmpty)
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

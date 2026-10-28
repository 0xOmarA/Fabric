import FabricCore
import FabricPresentation
import FabricStrings
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// What VoiceOver reads for a room the user marked unread (`read_markers.md`, "Unread markers": a marked room is
/// annotated as unread; ES 1.8.4, 1.8.9): the row's label says it is marked unread, and a room that is not marked
/// says nothing of the kind. The flag arrives as `m.marked_unread` room account data through the room ingest.
@MainActor
@Suite(.serialized, .scratchDirectory, .timeLimit(.minutes(1)))
struct MarkedUnreadRowTests {
    /// Of a marked room and a read one, only the marked room's label carries "marked unread", and its badge text is
    /// the unread dot.
    @Test func markedUnreadRowSpeaksItsState() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let marked = try RoomId("!flagged:example.org")
        let read = try RoomId("!read:example.org")
        try await store.joinAll([ListsRoom(room: marked, name: "Flagged", members: [ListsStore.alice]), ListsRoom(room: read, name: "Read", members: [ListsStore.alice])])
        try await store.syncRoomAccountData(marked, type: "m.marked_unread", content: #"{"unread":true}"#)
        let window = RoomListWindow(store: store)
        await window.run { Set(window.modelRooms) == [marked, read] && window.scheduler.state == .paused }
        let locale = Locale(identifier: "en_US_POSIX")

        // Act
        let items = window.model.content.items
        let markedItem = try #require(items.first { $0.id == marked })
        let readItem = try #require(items.first { $0.id == read })
        let markedLabel = RoomListText.accessibilityLabel(of: markedItem, locale: locale)
        let readLabel = RoomListText.accessibilityLabel(of: readItem, locale: locale)
        let markedBadge = RoomListText.badge(markedItem.badge, locale: locale)
        window.close()
        await store.release()

        // Assert
        #expect(markedItem.badge == .markedUnread)
        #expect(markedLabel.contains(L10n.a11yMarkedUnread()))
        #expect(readLabel.contains(L10n.a11yMarkedUnread()) == false)
        #expect(markedBadge == "•")
    }
}

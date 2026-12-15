import FabricCore
import FabricRichText
import FabricSync
import FabricTextLayout
import Testing

@testable import FabricPresentation

/// Adding a row changes only its room's layouts. A replacement counts as use of that room, without
/// charging the prepared lines twice.
@MainActor
struct LayoutCacheMutationTests {
    /// A reference makes a retained copy during the mutation observable without a timing threshold.
    private final class Marker {}

    /// The caller can modify the value without a second reference to the previous one in the store.
    @Test func changingAnExistingEntryHasExclusiveOwnership() {
        // Arrange
        var store = RecencyStore<String, Marker>(capacity: 2)
        store.set(Marker(), for: "studio")
        var unique = false

        // Act
        store.update("studio", default: Marker()) { marker in
            unique = isKnownUniquelyReferenced(&marker)
        }

        // Assert
        #expect(unique)
        #expect(store.count == 1)
    }

    /// Replace a layout in the oldest room, then add one room beyond the limit. The next oldest
    /// room leaves, and the byte count stays at the cost of exactly one layout per remaining room.
    @Test func replacingPreparedTextRenewsTheRoomAndReplacesItsCost() throws {
        // Arrange
        let cache = PreparedTextCache()
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let rooms = try (0...PreparedTextCache.rooms).map { index in
            TimelineKey(account: account, room: try RoomId("!layout\(index):example.org"), thread: .main)
        }
        let document = RichDocument(blocks: [.paragraph([.text(UserText("A layout"))])])
        let width = try LayoutWidth(points: 420)
        let request = LayoutRequest(document: document, width: width, style: .standard, names: NoMentionNames(), details: .allCollapsed)
        let key = LayoutKey(
            item: .event(try EventId("$layout")), revision: ContentRevision(document), width: width, style: StyleSheet.standard.revision, details: .allCollapsed)
        let text = TextLayoutEngine.preparedText(for: request)
        for timeline in rooms.dropLast() {
            cache.store(text, for: key, in: timeline)
        }
        let full = cache.bytes

        // Act
        let replacement = TextLayoutEngine.preparedText(for: request)
        cache.store(replacement, for: key, in: rooms[0])
        let afterReplacement = cache.bytes
        cache.store(text, for: key, in: rooms[PreparedTextCache.rooms])

        // Assert
        #expect(full > 0)
        #expect(afterReplacement == full)
        #expect(cache.bytes == full)
        #expect(cache.roomCount == PreparedTextCache.rooms)
        #expect(cache.text(for: key, in: rooms[0]) === replacement)
        #expect(cache.text(for: key, in: rooms[1]) == nil)
        #expect(cache.text(for: key, in: rooms[PreparedTextCache.rooms]) === text)
    }
}

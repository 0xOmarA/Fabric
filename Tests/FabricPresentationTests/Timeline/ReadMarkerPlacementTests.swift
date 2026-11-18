import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// The read-marker line and Go > Jump to First Unread follow the room's `m.fully_read` marker and fall back to the
/// read receipt only when no marker is known (spec `read_markers.md`: "If the event does not exist on the user's
/// account data, the fully read marker should be considered to be the user's read receipt location"; PN 5.1, ES 3.2).
@MainActor
@Suite(.scratchDirectory)
struct ReadMarkerPlacementTests {
    /// The room.
    static let room = try! RoomId("!marker:example.org")

    /// The account read up to `$m3` (receipt) but its fully-read marker, set on another device, is at `$m1`: the line
    /// sits after `$m1`.
    @Test func lineSitsAtFullyReadNotAtTheNewerReceipt() async throws {
        // Arrange
        let store = try await Self.prepared()
        try await store.receipt(Self.room, from: PresentationStore.me, at: "$m3")
        try await store.fullyRead(Self.room, at: "$m1")
        let frames = TestFrames()

        // Act
        let model = TimelineModel(context: store.timelineContext(frames: frames), room: Self.room, thread: .main)
        await frames.run { model.statistics.applications == 1 }
        let line = Self.eventBeforeLine(model)

        // Assert
        #expect(line == (try EventId("$m1")))
        await store.release()
    }

    /// Another client moves only the fully-read marker (no receipt): the open timeline's line moves with it.
    @Test func fullyReadMovedWithoutAReceiptMovesTheLine() async throws {
        // Arrange
        let store = try await Self.prepared()
        try await store.receipt(Self.room, from: PresentationStore.me, at: "$m1")
        try await store.fullyRead(Self.room, at: "$m1")
        let frames = TestFrames()
        let model = TimelineModel(context: store.timelineContext(frames: frames), room: Self.room, thread: .main)
        await frames.run { model.statistics.applications == 1 }
        let before = Self.eventBeforeLine(model)

        // Act
        try await store.fullyRead(Self.room, at: "$m3")
        await frames.run { model.statistics.applications == 2 }
        let after = Self.eventBeforeLine(model)

        // Assert
        #expect(before == (try EventId("$m1")))
        #expect(after == (try EventId("$m3")))
        await store.release()
    }

    /// No `m.fully_read` is stored: the line sits at the read receipt.
    @Test func missingFullyReadFallsBackToTheReceipt() async throws {
        // Arrange
        let store = try await Self.prepared()
        try await store.receipt(Self.room, from: PresentationStore.me, at: "$m2")
        let frames = TestFrames()

        // Act
        let model = TimelineModel(context: store.timelineContext(frames: frames), room: Self.room, thread: .main)
        await frames.run { model.statistics.applications == 1 }
        let line = Self.eventBeforeLine(model)

        // Assert
        #expect(line == (try EventId("$m2")))
        await store.release()
    }

    /// The marker names an event the store has not placed, so its position is unknown: the line sits at the receipt.
    @Test func unresolvedFullyReadFallsBackToTheReceipt() async throws {
        // Arrange
        let store = try await Self.prepared()
        try await store.receipt(Self.room, from: PresentationStore.me, at: "$m2")
        try await store.fullyRead(Self.room, at: "$elsewhere")
        let frames = TestFrames()

        // Act
        let model = TimelineModel(context: store.timelineContext(frames: frames), room: Self.room, thread: .main)
        await frames.run { model.statistics.applications == 1 }
        let line = Self.eventBeforeLine(model)

        // Assert
        #expect(line == (try EventId("$m2")))
        await store.release()
    }

    /// Jump to First Unread lands on the first event after the line, the marker's position, not after the newer receipt.
    @Test func jumpToFirstUnreadUsesTheSamePosition() async throws {
        // Arrange
        let store = try await Self.prepared()
        try await store.receipt(Self.room, from: PresentationStore.me, at: "$m3")
        try await store.fullyRead(Self.room, at: "$m1")
        let search = FirstUnreadSearch(user: PresentationStore.me, readers: store.readers)

        // Act
        let first = await search.firstUnread(in: Self.room)

        // Assert
        #expect(first == .event(try EventId("$m2")))
        await store.release()
    }

    /// A store with the room and Alice's four messages `$m1` to `$m4`.
    static func prepared() async throws -> PresentationStore {
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Marker", members: [PresentationStore.alice])
        try await store.sync((1...4).map { TestMessage("$m\($0)", in: Self.room, body: "message \($0)", at: 1_700_000_100_000 + Int64($0) * 1_000) })
        return store
    }

    /// The event of the last event row before the read-marker line, if the timeline shows the line.
    static func eventBeforeLine(_ model: TimelineModel) -> EventId? {
        var last: EventId?
        for row in model.rows {
            switch row.id {
            case .readMarker: return last
            case .item(.event(let event)): last = event
            case .item, .daySeparator, .collapsed, .windowEdge: continue
            }
        }
        return nil
    }
}

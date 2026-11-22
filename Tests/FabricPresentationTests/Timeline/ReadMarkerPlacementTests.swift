import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// The read-marker line (the New line) and Go > Jump to First Unread sit where the sidebar's count says the unread
/// messages start (`UnreadStart`: the account's receipts, its join and its newest own message), never at the room's
/// `m.fully_read` marker, which another client may have left behind or ahead of them (the lead's decision for the owner's
/// report R10, 2026-11-17, over `read_markers.md`'s rule that the marker places the line). The marker is still written
/// with the receipt for other clients.
@MainActor
@Suite(.scratchDirectory)
struct ReadMarkerPlacementTests {
    /// The room.
    static let room = try! RoomId("!marker:example.org")

    /// The account read up to `$m3` (receipt) but its fully-read marker, set on another device, is at `$m1`: the line
    /// sits after `$m3`, where the count's unread messages start.
    @Test func lineSitsAtTheReceiptNotAtAnOlderFullyRead() async throws {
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
        #expect(line == (try EventId("$m3")))
        await store.release()
    }

    /// Another client moved only the fully-read marker ahead, to `$m3` (no receipt): the line stays after the receipt at
    /// `$m1`, since the count still counts `$m2` to `$m4` unread.
    @Test func fullyReadAheadOfTheReceiptLeavesTheLineAtTheReceipt() async throws {
        // Arrange
        let store = try await Self.prepared()
        try await store.receipt(Self.room, from: PresentationStore.me, at: "$m1")
        try await store.fullyRead(Self.room, at: "$m3")
        let frames = TestFrames()

        // Act
        let model = TimelineModel(context: store.timelineContext(frames: frames), room: Self.room, thread: .main)
        await frames.run { model.statistics.applications == 1 }
        let line = Self.eventBeforeLine(model)

        // Assert
        #expect(line == (try EventId("$m1")))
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

    /// Jump to First Unread lands on the message under the line: after the receipt at `$m3`, not after the older marker.
    @Test func jumpToFirstUnreadUsesTheSamePosition() async throws {
        // Arrange
        let store = try await Self.prepared()
        try await store.receipt(Self.room, from: PresentationStore.me, at: "$m3")
        try await store.fullyRead(Self.room, at: "$m1")
        let search = FirstUnreadSearch(user: PresentationStore.me, readers: store.readers)

        // Act
        let first = await search.firstUnread(in: Self.room)

        // Assert
        #expect(first == .event(try EventId("$m4")))
        await store.release()
    }

    /// The New line sits between the first unread message and its date divider.
    @Test func firstUnreadLineFollowsTheDateDivider() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Planning", members: [PresentationStore.alice])
        try await store.sync([
            TestMessage("$read", in: Self.room, body: "Yesterday's plan", at: 1_700_000_000_000),
            TestMessage("$m1", in: Self.room, body: "Today's plan", at: 1_700_086_400_000),
        ])
        try await store.receipt(Self.room, from: PresentationStore.me, at: "$read")

        // Act
        let probe = await TimelineProbe.open(store, room: Self.room)
        let rows = probe.rows
        await store.release()

        // Assert
        let marker = try #require(rows.firstIndex { $0.id == .readMarker })
        let first = TimelineRowID.item(.event(try EventId("$m1")))
        #expect(rows.dropFirst(marker + 1).first?.id == first)
        #expect(rows.prefix(marker).last.map { row in
            if case .daySeparator = row.id { true } else { false }
        } == true)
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
            case .item, .daySeparator, .collapsed, .windowEdge, .invitationStart: continue
            }
        }
        return nil
    }
}

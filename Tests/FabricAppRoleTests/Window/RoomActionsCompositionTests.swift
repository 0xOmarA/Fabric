import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricProtocol
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Foundation
import Testing

/// The account's room actions Mark as Unread, Pin, Unpin, Move to Low Priority and Remove from Low Priority composed
/// over the production composition (ES 1.8.8; `read_markers.md` "Unread markers", `tags.md`): each action reaches the
/// store as the intents the owner imported, read back from the store, never from a mock, and the room list follows the
/// server's echo. The echo is the room's `m.tag` as the queued edits leave it (`SharedDocumentPending.overlaid`, the
/// merge the edits themselves send), stored through the owner's writer as a `/sync` response's room account data is
/// (weaker oracle; the wire is checked against tuwunel by `RoomActionsEndpointTests`). Every wait runs through the scene:
/// it reads the store again at each commit of the window's feed, or runs the window's frames, until a condition holds,
/// and fails once the scene comes to rest without it; none waits on the clock.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RoomActionsCompositionTests {
    /// Mark as Unread on a room with nothing unread sets the stored flag and gives the row the marked badge, queues only
    /// the flag's publication (no receipt, no `m.fully_read`) and leaves the read position where it was. The Unread
    /// filter's inclusion of the room is `MarkedUnreadListTests.unreadFilterIncludesAMarkedOnlyRoom`, and the reset on
    /// opening it `WindowCommandsTests.openingAMarkedUnreadRoomResetsItsBadge`.
    @Test func markUnreadSetsTheFlagAndKeepsTheReadPosition() async throws {
        // Arrange
        let room = try RoomId("!room0:fabric.test")
        let own = SceneMessage.ownText("$own:fabric.test", in: room, body: "mine", at: 1_700_000_100_000)
        let open = try await OpenWindow.launch(rooms: 2, extra: [own])
        let positionBefore = try await Self.readPosition(open, room)

        // Act
        try await open.session.actions.markUnread(room)
        try await open.scene.waitForIntent("sync.publishMarker", of: open.account.key, feed: open.session.surface.feed)
        let flag = try await Self.flag(open, room)
        await open.scene.settle { Self.badge(open, room) == .markedUnread }
        let badge = Self.badge(open, room)
        let markers = try await Self.markerTargets(open)
        let positionAfter = try await Self.readPosition(open, room)
        await open.close()

        // Assert
        #expect(flag == .yes)
        #expect(badge == .markedUnread)
        #expect(markers == ["\(room.rawValue)|markedUnread"])
        #expect(positionAfter == positionBefore)
    }

    /// Pin with order 0.25 queues the removal of `m.lowpriority` (sent only where the server holds it) and then the
    /// addition of `m.favourite` at 0.25, and the echo moves the row into the favourites; Unpin queues the removal of
    /// `m.favourite`, and its echo returns the row to the rooms.
    @Test func pinTagsTheRoomFavouriteWithItsOrder() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2)
        let room = open.rooms[0]
        let quarter = try TagOrder(try JSONNumber("0.25"))

        // Act
        try await open.session.actions.pin(room, order: quarter)
        let pinned = try await Self.waitForTagEdits(2, open, room)
        let pinnedTags = try await Self.echo(open, room, onto: .absent)
        await open.scene.settle { Self.section(open, room) == .favourites }
        let sectionAfterPin = Self.section(open, room)
        try await open.session.actions.unpin(room)
        let unpinned = try await Self.waitForTagEdits(3, open, room)
        _ = try await Self.echo(open, room, onto: pinnedTags)
        await open.scene.settle { Self.section(open, room) == .rooms }
        let sectionAfterUnpin = Self.section(open, room)
        await open.close()

        // Assert
        #expect(pinned == [.roomTags(room, .remove(.lowPriority)), .roomTags(room, .add(.favourite, quarter))])
        #expect(sectionAfterPin == .favourites)
        #expect(Array(unpinned.dropFirst(2)) == [.roomTags(room, .remove(.favourite))])
        #expect(sectionAfterUnpin == .rooms)
    }

    /// Move to Low Priority on a pinned room queues the removal of `m.favourite` and then the addition of
    /// `m.lowpriority`, in that order on one lane, so the echo lands the row in Low Priority rather than leaving it
    /// pinned; Remove from Low Priority queues the removal, and its echo returns the row to the rooms.
    @Test func moveToLowPriorityLeavesThePinnedGrid() async throws {
        // Arrange
        let pinned = #"{"tags":{"m.favourite":{"order":0.5}}}"#
        let open = try await Self.launch(tags: pinned)
        let room = open.rooms[0]
        await open.scene.settle { Self.section(open, room) == .favourites }

        // Act
        try await open.session.actions.moveToLowPriority(room)
        let moved = try await Self.waitForTagEdits(2, open, room)
        let lanes = try await Self.tagEditLanes(open)
        let movedTags = try await Self.echo(open, room, onto: try Self.document(pinned))
        await open.scene.settle { Self.section(open, room) == .lowPriority }
        let sectionAfterMove = Self.section(open, room)
        try await open.session.actions.removeFromLowPriority(room)
        let removed = try await Self.waitForTagEdits(3, open, room)
        _ = try await Self.echo(open, room, onto: movedTags)
        await open.scene.settle { Self.section(open, room) == .rooms }
        let sectionAfterRemoval = Self.section(open, room)
        await open.close()

        // Assert
        #expect(moved == [.roomTags(room, .remove(.favourite)), .roomTags(room, .add(.lowPriority, nil))])
        #expect(lanes.count == 2)
        #expect(Set(lanes).count == 1)
        #expect(sectionAfterMove == .lowPriority)
        #expect(removed.last == .roomTags(room, .remove(.lowPriority)))
        #expect(removed.count == 3)
        #expect(sectionAfterRemoval == .rooms)
    }

    /// Pin on a Low Priority room first removes `m.lowpriority`, then adds `m.favourite`, so the echo pins the row and
    /// holds no `m.lowpriority` that a later Unpin would return it to.
    @Test func pinTakesALowPriorityRoomOutOfLowPriority() async throws {
        // Arrange
        let lowPriority = #"{"tags":{"m.lowpriority":{}}}"#
        let open = try await Self.launch(tags: lowPriority)
        let room = open.rooms[0]
        let half = try TagOrder(try JSONNumber("0.5"))
        await open.scene.settle { Self.section(open, room) == .lowPriority }

        // Act
        try await open.session.actions.pin(room, order: half)
        let pinned = try await Self.waitForTagEdits(2, open, room)
        _ = try await Self.echo(open, room, onto: try Self.document(lowPriority))
        await open.scene.settle { Self.section(open, room) == .favourites }
        let sectionAfterPin = Self.section(open, room)
        let stored = try await Self.storedTags(open, room)
        await open.close()

        // Assert
        #expect(pinned == [.roomTags(room, .remove(.lowPriority)), .roomTags(room, .add(.favourite, half))])
        #expect(sectionAfterPin == .favourites)
        #expect(stored?.entries == [RoomTagEntry(name: .favourite, order: "0.5")])
    }

    /// Launches over two rooms, the first holding the `m.tag` content `tags` as an earlier sync stored it.
    static func launch(tags: String) async throws -> OpenWindow {
        try await OpenWindow.launch(rooms: 2) { scene, account in
            try await scene.syncRoomAccountData(try RoomId("!room0:fabric.test"), type: "m.tag", content: tags, in: account.key)
        }
    }

    /// The server's echo of `room`'s queued tag edits: the `m.tag` content the live edits leave `synced` (the room's
    /// synced copy before them) as, stored in one live sync commit through the owning runtime's writer, as the room
    /// ingest stores a `/sync` response's room account data (`RoomAccountDataIngest`, DC 6.4 step 5e). Returns the
    /// content stored, the synced copy of the next echo.
    static func echo(_ open: OpenWindow, _ room: RoomId, onto synced: LatestDocument) async throws -> LatestDocument {
        let owner = try #require(await open.composition.process?.runtime.coordinator.runtime(of: open.account.key))
        let result = try await open.scene.read(open.account.key) { snapshot throws(StoreFailure) in
            try SharedDocumentPending.overlaid(.roomTags(room), synced: synced, in: snapshot)
        }
        let content: JSONObject =
            switch result {
            case .absent: JSONObject()
            case .present(let object): object
            }
        let event = Decoded<AccountDataEvent>.decode(
            from: try JSONDocument.parse(JSONValue.object(JSONObject(members: [
                JSONObject.Member(key: "type", value: "m.tag"), JSONObject.Member(key: "content", value: .object(content)),
            ])).encoded()).root)
        let origin = CommitOrigin.syncBatch(
            TraceID.random(), .incremental(.unobserved), .final(index: 0), position: try SyncPositionDigest(bytes: Array(repeating: 8, count: 32)))
        _ = try await owner.writer.write(origin, context: AppScene.context) { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                try RoomAccountDataIngest.apply([event], room: room, account: AppScene.me, in: &txn)
            }
        }
        return result
    }

    /// The tags the store holds for `room` from its synced `m.tag`.
    static func storedTags(_ open: OpenWindow, _ room: RoomId) async throws -> RoomTags? {
        try await open.scene.read(open.account.key) { snapshot throws(StoreFailure) -> RoomTags? in
            guard case .summarised(let summary) = try RoomSummaryRead.summary(of: room, in: snapshot) else {
                return nil
            }
            return summary.tags
        }
    }

    /// The tag document of the `m.tag` content `text`.
    static func document(_ text: String) throws -> LatestDocument {
        .present(try JSONObject(json: try JSONDocument.parse(Array(text.utf8)).root))
    }

    /// The badge of `room`'s row in the window's list.
    static func badge(_ open: OpenWindow, _ room: RoomId) -> RoomBadge? {
        open.session.list.displayed.first { $0.id == room }?.badge
    }

    /// The section of `room`'s row in the window's list.
    static func section(_ open: OpenWindow, _ room: RoomId) -> ListSection? {
        open.session.list.displayed.first { $0.id == room }?.section
    }

    /// The stored `m.marked_unread` flag of `room`.
    static func flag(_ open: OpenWindow, _ room: RoomId) async throws -> MarkedUnread? {
        try await open.scene.read(open.account.key) { snapshot throws(StoreFailure) -> MarkedUnread? in
            guard case .counted(let counts) = try UnreadRead.counts(of: room, account: AppScene.me, in: snapshot) else {
                return nil
            }
            return counts.markedUnread
        }
    }

    /// The effective read position of `room`'s main timeline.
    static func readPosition(_ open: OpenWindow, _ room: RoomId) async throws -> ReadPositionResult {
        try await open.scene.read(open.account.key) { snapshot throws(StoreFailure) -> ReadPositionResult in
            guard case .interned(let nid) = try snapshot.lookup(room) else {
                return .beforeEverything
            }
            return try ReadPosition.effective(room: nid, scope: .main, account: AppScene.me, in: snapshot)
        }
    }

    /// What each queued marker publication publishes (`room|target`), in creation order.
    static func markerTargets(_ open: OpenWindow) async throws -> [String] {
        try await open.scene.read(open.account.key) { snapshot throws(StoreFailure) in
            try snapshot.query(RoomActionIntentProbe.markerTargets, NoBindings())
        }
    }

    /// The lanes of the queued tag edits, in lane order.
    static func tagEditLanes(_ open: OpenWindow) async throws -> [String] {
        try await open.scene.read(open.account.key) { snapshot throws(StoreFailure) in
            try snapshot.query(RoomActionIntentProbe.sharedDocumentLanes, NoBindings())
        }
    }

    /// The live edits of `room`'s tags in lane order, once there are `count` of them, read now, at every commit of the
    /// window's feed and at rest (`AppScene.committed(feed:_:)`). When the scene comes to rest with fewer, the wait has
    /// recorded its issue there, and the edits the store then holds are returned for the test's expectations.
    static func waitForTagEdits(
        _ count: Int, _ open: OpenWindow, _ room: RoomId, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> [SharedDocumentEdit] {
        let edits = await open.scene.committed(feed: open.session.surface.feed, sourceLocation: sourceLocation) { () async -> [SharedDocumentEdit]? in
            guard let edits = try? await Self.tagEdits(open, room), edits.count >= count else {
                return nil
            }
            return edits
        }
        if let edits {
            return edits
        }
        return try await Self.tagEdits(open, room)
    }

    /// The live edits of `room`'s tags, in lane order.
    static func tagEdits(_ open: OpenWindow, _ room: RoomId) async throws -> [SharedDocumentEdit] {
        try await open.scene.read(open.account.key) { snapshot throws(StoreFailure) in
            try SharedDocumentPending.edits(for: .roomTags(room), in: snapshot)
        }
    }
}

/// Reads of the intents the room actions queue.
enum RoomActionIntentProbe: StoreQuery {
    /// The natural key of every marker publication (`room|target`, after the kind and its NUL separator), in creation
    /// order.
    case markerTargets
    /// The lane of every shared-document edit, in lane order.
    case sharedDocumentLanes

    /// No parameters.
    typealias Bindings = NoBindings
    /// One text per intent.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .markerTargets:
            "SELECT CAST(substr(idempotency_key, 20) AS TEXT) FROM intent WHERE kind = 'sync.publishMarker' ORDER BY created_commit, rowid"
        case .sharedDocumentLanes:
            "SELECT lane FROM intent WHERE kind = 'sync.sharedDocumentEdit' ORDER BY lane_seq, created_commit"
        }
    }

    /// `work`.
    var module: SchemaModuleID { SchemaModuleID("work") }
}

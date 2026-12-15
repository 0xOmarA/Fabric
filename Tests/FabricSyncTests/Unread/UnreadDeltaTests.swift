import FabricCore
import FabricProtocol
import FabricStore
@testable import FabricSync
import FabricTestScratchTesting
import Testing

/// The live-end delta of the counts on rows with a gap or an unloaded own receipt (DC 11.4, `AddableRows`): every
/// case where adding the new events would not give what counting the scope again gives is counted again, and every
/// other case adds, so the stored rows always equal a rebuild.
@Suite(.scratchDirectory)
struct UnreadDeltaTests {
    /// The room every test uses.
    static let room = try! RoomId("!delta:example.org")

    /// Messages after a limited batch add to the main row, which keeps the batch's gap as its oldest gap after the
    /// position, and a second limited batch adds its own gap without replacing it.
    @Test func messagesAfterALimitedBatchAddToTheRowThatKeepsItsOldestGap() async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)
        try await fixture.sync(Self.room, [.message("$a")], edges: try UnreadEdges.first())
        let limited = try await fixture.sync(Self.room, [.message("$c")], edges: try UnreadEdges.next(since: 1, limit: 1, limited: .limited, prevBatch: 2))
        let gap = try #require(limited.gapsPlaced.first?.gap)

        // Act
        try await fixture.sync(Self.room, [.message("$d"), .mention("$e")], edges: try UnreadEdges.next(since: 3, limit: 20))
        let later = try await fixture.sync(Self.room, [.message("$g")], edges: try UnreadEdges.next(since: 5, limit: 1, limited: .limited, prevBatch: 6))
        let laterGap = try #require(later.gapsPlaced.first?.gap)
        let counts = try await fixture.mainCounts(Self.room)
        let stored = try await fixture.storedFirstGap(Self.room, scope: .main)

        // Assert
        #expect(counts.unread == .atLeast(5, UnreadUncertainty(causes: [.gap(gap), .gap(laterGap)])))
        #expect(counts.highlight == .atLeast(1, UnreadUncertainty(causes: [.gap(gap), .gap(laterGap)])))
        #expect(stored == gap)
        #expect(try await fixture.auditMatches(Self.room))
    }

    /// A batch that repeats the events on both sides of the row's only gap proves them adjacent and closes the gap:
    /// the row's oldest gap after its position is gone, so the scope is counted again and its count is exact.
    @Test func batchClosingTheRowsGapMakesTheCountExact() async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)
        try await fixture.sync(Self.room, [.message("$a")], edges: try UnreadEdges.first())
        let limited = try await fixture.sync(Self.room, [.message("$c")], edges: try UnreadEdges.next(since: 1, limit: 1, limited: .limited, prevBatch: 2))
        let gap = try #require(limited.gapsPlaced.first?.gap)
        let before = try await fixture.mainCounts(Self.room)

        // Act
        let closing = try await fixture.sync(Self.room, [.message("$a"), .message("$c"), .message("$d")], edges: try UnreadEdges.next(since: 3, limit: 20))
        let after = try await fixture.mainCounts(Self.room)

        // Assert
        #expect(before.unread == .atLeast(2, UnreadUncertainty(causes: [.gap(gap)])))
        #expect(closing.gapsClosed == [gap])
        #expect(after.unread == .exact(3))
        #expect(try await fixture.auditMatches(Self.room))
    }

    /// A limited batch flags every row of the room, the thread's too, with its gap, which lies after every read
    /// position; the rows equal a rebuild.
    @Test func limitedBatchFlagsTheMainAndTheThreadRowsWithItsGap() async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)
        let root = try EventId("$root")
        try await fixture.sync(Self.room, [.message("$root"), .threadReply("$t1", root: root)], edges: try UnreadEdges.first())

        // Act
        let limited = try await fixture.sync(Self.room, [.message("$m")], edges: try UnreadEdges.next(since: 2, limit: 1, limited: .limited, prevBatch: 3))
        let gap = try #require(limited.gapsPlaced.first?.gap)
        let rootNid = try await fixture.nid(root)
        guard case .counted(let counts) = try await fixture.counts(Self.room) else {
            throw UnreadFixtureError.notCounted
        }

        // Assert
        #expect(counts.main.unread == .atLeast(2, UnreadUncertainty(causes: [.gap(gap)])))
        #expect(counts.threads[rootNid]?.unread == .atLeast(1, UnreadUncertainty(causes: [.gap(gap)])))
        #expect(try await fixture.storedFirstGap(Self.room, scope: .thread(root: rootNid)) == gap)
        #expect(try await fixture.auditMatches(Self.room))
    }

    /// A limited batch that holds no event still records its gap after every read position, with nothing appended to
    /// find it by: the timeline changed with no event placed in main, so every row is counted again and gets the gap.
    @Test func limitedBatchHoldingNoEventFlagsTheMainAndTheThreadRowsWithItsGap() async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)
        let root = try EventId("$root")
        try await fixture.sync(Self.room, [.message("$root"), .threadReply("$t1", root: root)], edges: try UnreadEdges.first())

        // Act
        let limited = try await fixture.sync(Self.room, [], edges: try UnreadEdges.next(since: 2, limit: 1, limited: .limited, prevBatch: 3))
        let gap = try #require(limited.gapsPlaced.first?.gap)
        let rootNid = try await fixture.nid(root)
        guard case .counted(let counts) = try await fixture.counts(Self.room) else {
            throw UnreadFixtureError.notCounted
        }

        // Assert
        #expect(counts.main.unread == .atLeast(1, UnreadUncertainty(causes: [.gap(gap)])))
        #expect(counts.threads[rootNid]?.unread == .atLeast(1, UnreadUncertainty(causes: [.gap(gap)])))
        #expect(try await fixture.storedFirstGap(Self.room, scope: .thread(root: rootNid)) == gap)
        #expect(try await fixture.auditMatches(Self.room))
    }

    /// A row with a gap that a build before the gap bits wrote (no oldest gap recorded) is counted again on the next
    /// message, which records the gap.
    @Test func rowWithoutItsOldestGapRecordedIsCountedAgainByTheNextMessage() async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)
        let limited = try await fixture.sync(Self.room, [.message("$a")], edges: try UnreadEdges.next(since: 0, limit: 1, limited: .limited, prevBatch: 0))
        let gap = try #require(limited.gapsPlaced.first?.gap)
        try await fixture.write { txn throws(StoreFailure) in
            try txn.execute(UnreadCertaintyStrip.gapBits, NoBindings(), effect: .bookkeeping)
        }
        let stripped = try await fixture.storedFirstGap(Self.room, scope: .main)

        // Act
        try await fixture.sync(Self.room, [.message("$b")], edges: try UnreadEdges.next(since: 1, limit: 20))
        let restored = try await fixture.storedFirstGap(Self.room, scope: .main)

        // Assert
        #expect(stripped == nil)
        #expect(restored == gap)
        #expect(try await fixture.mainCounts(Self.room).unread == .atLeast(2, UnreadUncertainty(causes: [.gap(gap)])))
        #expect(try await fixture.auditMatches(Self.room))
    }

    /// Rows with the `gap` flag but no oldest gap recorded, as a sync version 5 build stores them (and as a build
    /// before the gap bits writes them after a downgrade), equal a rebuild while their counts and flags are right: the
    /// audit compares the oldest gap only where the row records one, so an upgraded store is neither reported nor
    /// repaired for rows whose counts are correct.
    @Test func rowsWithTheGapFlagAndNoOldestGapRecordedAuditAsTheirRebuild() async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)
        let root = try EventId("$root")
        try await fixture.sync(Self.room, [.message("$root"), .threadReply("$t1", root: root)], edges: try UnreadEdges.first())
        let limited = try await fixture.sync(Self.room, [.message("$m")], edges: try UnreadEdges.next(since: 2, limit: 1, limited: .limited, prevBatch: 3))
        let gap = try #require(limited.gapsPlaced.first?.gap)
        let rootNid = try await fixture.nid(root)
        let recorded = try await fixture.auditMatches(Self.room)

        // Act
        try await fixture.write { txn throws(StoreFailure) in
            try txn.execute(UnreadCertaintyStrip.gapBits, NoBindings(), effect: .bookkeeping)
        }
        let stripped = try await fixture.auditMatches(Self.room)

        // Assert
        #expect(recorded)
        #expect(try await fixture.storedFirstGap(Self.room, scope: .main) == nil)
        #expect(try await fixture.storedFirstGap(Self.room, scope: .thread(root: rootNid)) == nil)
        #expect(try await fixture.mainCounts(Self.room).unread == .atLeast(2, UnreadUncertainty(causes: [.gap(gap)])))
        #expect(stripped)
    }

    /// A row that records a gap other than its oldest one after the position differs from its rebuild: the audit still
    /// compares every oldest gap a row records.
    @Test func rowRecordingAGapOtherThanItsOldestDiffersFromItsRebuild() async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)
        try await fixture.sync(Self.room, [.message("$a")], edges: try UnreadEdges.first())
        let first = try await fixture.sync(Self.room, [.message("$c")], edges: try UnreadEdges.next(since: 1, limit: 1, limited: .limited, prevBatch: 2))
        let later = try await fixture.sync(Self.room, [.message("$e")], edges: try UnreadEdges.next(since: 3, limit: 1, limited: .limited, prevBatch: 4))
        let oldest = try #require(first.gapsPlaced.first?.gap)
        let newer = try #require(later.gapsPlaced.first?.gap)
        let recorded = try await fixture.storedFirstGap(Self.room, scope: .main)

        // Act
        try await fixture.write { txn throws(StoreFailure) in
            try txn.execute(UnreadMainGapSet.room, newer.value, effect: .bookkeeping)
        }
        let replaced = try await fixture.storedFirstGap(Self.room, scope: .main)

        // Assert
        #expect(recorded == oldest)
        #expect(replaced == newer)
        #expect(try await fixture.auditMatches(Self.room) == false)
    }

    /// While the bootstrap chunk is pending and no own receipt is stored, the main row of an unencrypted room is
    /// floored by the server's counts (U1): a new message counts the scope again, so notify stays the floor instead of
    /// the floor plus one.
    @Test func flooredMainRowIsCountedAgainSoTheFloorDoesNotGrowWithTheMessages() async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)
        try await fixture.setBootstrap(.pending, notificationHint: 10, room: Self.room, recount: true)
        try await fixture.sync(Self.room, [.message("$a")], edges: try UnreadEdges.first())
        let before = try await fixture.mainCounts(Self.room)

        // Act
        try await fixture.sync(Self.room, [.message("$b")], edges: try UnreadEdges.next(since: 1, limit: 20))
        let after = try await fixture.mainCounts(Self.room)

        // Assert
        #expect(before.unread == .atLeast(1, UnreadUncertainty(causes: [.ownReceiptUnknown])))
        #expect(before.notify == .atLeast(10, UnreadUncertainty(causes: [.ownReceiptUnknown])))
        #expect(after.unread == .atLeast(2, UnreadUncertainty(causes: [.ownReceiptUnknown])))
        #expect(after.notify == .atLeast(10, UnreadUncertainty(causes: [.ownReceiptUnknown])))
        #expect(try await fixture.auditMatches(Self.room))
    }

    /// A standalone count update can raise or lower the server floor before the
    /// first receipt arrives, even without a new message or membership change.
    @Test func changedNotificationHintsUpdateOnlyThePendingFloor() async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)
        try await fixture.setBootstrap(.pending, notificationHint: 10, room: Self.room, recount: true)
        try await fixture.sync(Self.room, [.message("$a")], edges: try UnreadEdges.first())
        func report(_ count: Int64) async throws {
            let unread = UnreadNotificationCounts(highlightCount: .present(0), notificationCount: .present(count))
            let hints = ServerRoomHints(summary: .none, unread: unread, threadUnread: .absent)
            try await fixture.write { txn throws(StoreFailure) in
                try ServerHintWrites.write(hints, room: Self.room, in: &txn)
            }
        }

        // Act
        try await report(16)
        let raised = try await fixture.mainCounts(Self.room)
        try await report(4)
        let lowered = try await fixture.mainCounts(Self.room)
        try await fixture.setBootstrap(.done, notificationHint: nil, room: Self.room, recount: true)
        let known = try await fixture.mainCounts(Self.room)
        try await report(21)

        // Assert
        #expect(raised.notify == .atLeast(16, UnreadUncertainty(causes: [.ownReceiptUnknown])))
        #expect(lowered.notify == .atLeast(4, UnreadUncertainty(causes: [.ownReceiptUnknown])))
        #expect(try await fixture.mainCounts(Self.room) == known)
        #expect(try await fixture.auditMatches(Self.room))
    }

    /// A store written before counts were bounded where they are decoded may hold a server's count of `Int64.max`
    /// (hostile-input audit A10): at the next launch the floor it gives is the wire's ceiling, a billion, not
    /// `Int.max`, so the Dock badge and every sum over rooms stay far from overflowing.
    @Test func aStoredCountAtTheEndOfTheRangeFloorsAtTheWiresCeiling() async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)
        try await fixture.setBootstrap(.pending, notificationHint: .max, room: Self.room, recount: true)

        // Act
        try await fixture.sync(Self.room, [.message("$a")], edges: try UnreadEdges.first())
        let counts = try await fixture.mainCounts(Self.room)

        // Assert
        #expect(counts.notify == .atLeast(Int(WireNumber.countCeiling), UnreadUncertainty(causes: [.ownReceiptUnknown])))
        #expect(try await fixture.auditMatches(Self.room))
    }

    /// The floored main row of an unencrypted room is counted again when the batch that places the next message also
    /// makes the room encrypted (a valid `m.room.encryption`) or of unknown encryption (an invalid one): that change
    /// marks only the room's state, and the row was floored when it was stored, so adding the message to it would keep
    /// the floor the room no longer has. notify is the two messages, not the floor plus one.
    @Test(arguments: [#"{"algorithm":"m.megolm.v1.aes-sha2"}"#, #"{"algorithm":7}"#])
    func flooredMainRowIsCountedAgainWhenTheBatchEndsTheRoomsUnencryptedState(encryption: String) async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)
        try await fixture.setBootstrap(.pending, notificationHint: 10, room: Self.room, recount: true)
        try await fixture.sync(Self.room, [.message("$a")], edges: try UnreadEdges.first())
        let before = try await fixture.mainCounts(Self.room)
        let state = UnreadEvent(id: try EventId("$enc"), sender: UnreadFixture.alice, type: "m.room.encryption", stateKey: "", content: encryption)

        // Act
        try await fixture.sync(Self.room, state: state, then: [.message("$b")], edges: try UnreadEdges.next(since: 1, limit: 20))
        let after = try await fixture.mainCounts(Self.room)

        // Assert
        #expect(before.notify == .atLeast(10, UnreadUncertainty(causes: [.ownReceiptUnknown])))
        #expect(after.unread == .atLeast(2, UnreadUncertainty(causes: [.ownReceiptUnknown])))
        #expect(after.notify == .atLeast(2, UnreadUncertainty(causes: [.ownReceiptUnknown])))
        #expect(try await fixture.auditMatches(Self.room))
    }

    /// A row whose own receipt was unknown while the bootstrap chunk was pending is counted again on the next message
    /// once the chunk is done, which no mark announces, so the `ownReceiptUnknown` cause goes and the count is exact.
    @Test func unknownReceiptRowIsCountedAgainOnceTheBootstrapIsDone() async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)
        try await fixture.setBootstrap(.pending, notificationHint: nil, room: Self.room, recount: true)
        try await fixture.sync(Self.room, [.message("$a")], edges: try UnreadEdges.first())
        try await fixture.sync(Self.room, [.message("$b")], edges: try UnreadEdges.next(since: 1, limit: 20))
        let pending = try await fixture.mainCounts(Self.room)
        try await fixture.setBootstrap(.done, notificationHint: nil, room: Self.room, recount: false)

        // Act
        try await fixture.sync(Self.room, [.message("$c")], edges: try UnreadEdges.next(since: 2, limit: 20))
        let done = try await fixture.mainCounts(Self.room)

        // Assert
        #expect(pending.unread == .atLeast(2, UnreadUncertainty(causes: [.ownReceiptUnknown])))
        #expect(done.unread == .exact(3))
        #expect(try await fixture.auditMatches(Self.room))
    }
}

extension UnreadFixture {
    /// The oldest gap after the position that the stored row of `scope` records.
    fileprivate func storedFirstGap(_ room: RoomId, scope: TimelineScope) async throws -> GapID? {
        try await read { txn throws(StoreFailure) in
            guard case .interned(let nid) = try txn.lookup(room) else {
                return nil
            }
            let (code, root): (Int64, Int64) =
                switch scope {
                case .main: (2, -1)
                case .thread(let root): (3, root.value)
                }
            guard let certainty = try txn.query(UnreadCertaintyProbe.ofScope, Parameters(nid, code, root)).first else {
                return nil
            }
            return try? GapID((certainty >> 32) & 0x7FFF_FFFF)
        }
    }

    /// Merges one sync batch whose timeline is the state event `state` followed by `events`, applying `state` to the
    /// room's state first in the same transaction, as the batch applier does with a batch's `state_after`.
    fileprivate func sync(_ room: RoomId, state: UnreadEvent, then events: [UnreadEvent], edges: SyncTimelineEdges) async throws {
        let raw = String(decoding: state.batchEvent.raw, as: UTF8.self)
        let delta = try RoomEvents.join(RoomEvents.after([try RoomEvents.decode(raw, in: room)]), in: room)
        let batch = try ServerOrderedBatch(room: room, events: ([state] + events).map(\.batchEvent), arrival: .liveSync, edges: .sync(edges))
        try await write { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                _ = try RoomStateIngest(account: Self.me).apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
                let evidence = ContinuityEvidence.ofSync(edges, eventCount: batch.events.count, liveEnd: try TimelineMerge.liveEnd(of: room, in: txn))
                let outcome = try TimelineMerge.apply(batch, at: .liveEnd, evidence: evidence, in: &txn)
                try ReceiptResolution.resolve(after: outcome, room: room, account: Self.me, in: &txn)
            }
        }
    }

    /// Sets the room's bootstrap state and the server's notification count without marking anything, as the bootstrap
    /// plan's own writes leave the counts unmarked; with `recount`, the room's counts are then rebuilt, as for a room
    /// the skeleton lists before its rows exist.
    fileprivate func setBootstrap(_ bootstrap: RoomBootstrap, notificationHint: Int64?, room: RoomId, recount: Bool) async throws {
        let counts = counts
        try await write { txn throws(StoreFailure) in
            let nid = try txn.intern(room)
            try txn.execute(UnreadBootstrapSet.room, Parameters(bootstrap, nid), effect: .bookkeeping)
            if let notificationHint {
                try txn.execute(UnreadHintSet.room, Parameters(nid, notificationHint), effect: .bookkeeping)
            }
            if recount {
                try counts.rebuildRoom(room, in: &txn)
            }
        }
    }
}

/// The stored certainty of one row.
private enum UnreadCertaintyProbe: StoreQuery {
    /// By room, scope code and root.
    case ofScope

    /// Room, scope code, root placeholder or root.
    typealias Bindings = Parameters<RoomNid, Int64, Int64>
    /// The certainty.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT certainty FROM room_unread WHERE room_nid = ?1 AND thread = ?2 AND root_nid = ?3" }
    /// `sync`.
    var module: SchemaModuleID { SyncModule.id }
}

/// Clears the gap bits of every row, as a build before them writes the certainty.
private enum UnreadCertaintyStrip: StoreStatement {
    /// Every row.
    case gapBits

    /// None.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString { "UPDATE room_unread SET certainty = certainty & 4294967295" }
    /// `sync`.
    var module: SchemaModuleID { SyncModule.id }
}

/// Records another oldest gap in the main rows, keeping their flags and counts.
private enum UnreadMainGapSet: StoreStatement {
    /// Every main row.
    case room

    /// The gap ID.
    typealias Bindings = Int64

    /// The SQL.
    var sql: StaticString { "UPDATE room_unread SET certainty = (certainty & 4294967295) | (?1 << 32) WHERE thread = 2" }
    /// `sync`.
    var module: SchemaModuleID { SyncModule.id }
}

/// Sets a room's bootstrap state.
private enum UnreadBootstrapSet: StoreStatement {
    /// One room.
    case room

    /// The state and the room.
    typealias Bindings = Parameters<RoomBootstrap, RoomNid>

    /// The SQL.
    var sql: StaticString { "UPDATE room_meta SET bootstrap = ?1 WHERE room_nid = ?2" }
    /// `sync`.
    var module: SchemaModuleID { SyncModule.id }
}

/// Stores a room's server notification count.
private enum UnreadHintSet: StoreStatement {
    /// One room.
    case room

    /// The room and the count.
    typealias Bindings = Parameters<RoomNid, Int64>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO server_hint (room_nid, notification_count, highlight_count, updated_commit) VALUES (?1, ?2, 0, 1)
        ON CONFLICT (room_nid) DO UPDATE SET notification_count = excluded.notification_count
        """
    }
    /// `sync`.
    var module: SchemaModuleID { SyncModule.id }
}

import FabricCore
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// The cost of room savepoints in a sync segment (DC 4.1, 6.4): the commit pipeline's bookkeeping across many rooms,
/// each inside its own savepoint with its projections run there, and the writes inside one large room's savepoint.
/// Release budgets, run by `scripts/test.sh bench`.
@Suite(.scratchDirectory)
struct WriteTransactionBudgetTests {
    /// Two thousand rooms of ten events each, every room isolated and projected inside its savepoint, commit in one
    /// transaction within 250 ms. A room's projection run and savepoint must cost the room's own marks: when either
    /// walks or copies every mark of the transaction, the segment is quadratic and takes seconds.
    @Test func segmentOfTwoThousandIsolatedRoomsCommitsWithinBudget() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let writer = try await fixture.writer(registry: try ProjectionRegistry([PerEventProbe(), SegmentTotals()]))
        let segment = try SegmentPlan(rooms: 2_000, eventsPerRoom: 10)
        let clock = ContinuousClock()
        let start = clock.now

        // Act
        let record = try await writer.write(.commandImport(StoreFixture.trace), context: StoreFixture.context) { txn throws(StoreFailure) in
            try segment.apply(in: &txn)
        }.record
        let elapsed = clock.now - start

        // Assert
        #expect(record.changes.scopes(of: .summary).count == 2_000)
        #expect(record.changes.scopes(of: .timeline).count == 2_000 * 11)
        #expect(elapsed < .milliseconds(250))
    }

    /// One room applied in 2,000 parts of ten events each, every part isolated and projected inside its savepoint (as
    /// the state parts of an oversized room are), commits in one transaction within 250 ms. A part's projection run must
    /// cost the marks the part added: when it compares the marks the transaction already holds with those each
    /// projection consumed, every part walks the room's earlier parts again and the room is quadratic in its parts.
    @Test func partsOfOneRoomProjectedInTurnCommitWithinBudget() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let writer = try await fixture.writer(registry: try ProjectionRegistry([PerEventProbe(), SegmentTotals()]))
        let segment = try SegmentPlan(partsOfOneRoom: 2_000, eventsPerPart: 10)
        let clock = ContinuousClock()
        let start = clock.now

        // Act
        let record = try await writer.write(.commandImport(StoreFixture.trace), context: StoreFixture.context) { txn throws(StoreFailure) in
            try segment.apply(in: &txn)
        }.record
        let elapsed = clock.now - start

        // Assert
        #expect(record.changes.scopes(of: .summary).count == 1)
        #expect(record.changes.scopes(of: .timeline).count == 1 + 2_000 * 10)
        #expect(elapsed < .milliseconds(250))
    }

    /// Twenty thousand users interned inside one room savepoint that already rewrote 100,000 rows commit within
    /// 150 ms. An interning insert that needs a statement journal copies its pages into the savepoint's in-memory
    /// sub-journal and walks that whole journal when it ends, so each insert costs the savepoint's earlier writes and a
    /// large join (one user per member) takes seconds.
    @Test func usersInternedInsideALargeRoomSavepointCommitWithinBudget() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh(modules: [DataCoreModule.self, ProbeModule.self])
        let writer = try await fixture.writer()
        _ = try await writer.write(.commandImport(StoreFixture.trace), context: StoreFixture.context) { txn throws(StoreFailure) in
            try txn.execute(ProbeFill.items, Parameters(Int64(100_000), "!filler:example.org"), effect: .bookkeeping)
        }
        let room = try RoomId("!large:example.org")
        let users = try (0..<20_000).map { try UserId("@member\($0):example.org") }
        let clock = ContinuousClock()
        let start = clock.now

        // Act
        let interned = try await writer.write(.commandImport(StoreFixture.trace), context: StoreFixture.context) { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { inner throws(StoreFailure) -> [UserNid] in
                try inner.execute(ProbeTouchAll.items, NoBindings(), effect: .bookkeeping)
                var nids: [UserNid] = []
                for user in users {
                    nids.append(try inner.intern(user))
                }
                return nids
            }
        }.value
        let elapsed = clock.now - start
        let stored = try await fixture.readers().read { snapshot throws(StoreFailure) in try snapshot.lookup(users[19_999]) }.value

        // Assert
        #expect(Set(interned).count == 20_000)
        #expect(stored == .interned(interned[19_999]))
        #expect(elapsed < .milliseconds(150))
    }
}

/// The rooms and events of one synthetic segment.
private struct SegmentPlan {
    /// The rooms, or the parts of one room, with the events each one places.
    let rooms: [PlannedRoom]

    /// A segment of `rooms` rooms with `eventsPerRoom` events each.
    init(rooms: Int, eventsPerRoom: Int) throws {
        self.rooms = try (0..<rooms).map { index in
            let room = try RoomId("!segment\(index):example.org")
            let events = try (0..<eventsPerRoom).map { try EventId("$e\($0)_\(index)") }
            return PlannedRoom(room: room, events: events)
        }
    }

    /// One room split into `parts` parts of `eventsPerPart` events each, in order.
    init(partsOfOneRoom parts: Int, eventsPerPart: Int) throws {
        let room = try RoomId("!parted:example.org")
        self.rooms = try (0..<parts).map { part in
            let events = try (0..<eventsPerPart).map { try EventId("$e\($0)_part\(part)") }
            return PlannedRoom(room: room, events: events)
        }
    }

    /// Writes every room inside its savepoint, marking the room and each event, and runs the room's projections there.
    func apply(in txn: inout WriteTransaction) throws(StoreFailure) {
        for planned in rooms {
            let room = planned.room
            try txn.isolated(.room(room)) { inner throws(StoreFailure) in
                for event in planned.events {
                    try inner.execute(
                        ProbeInsert.item, Parameters(room.rawValue, event.rawValue, Int64(1)),
                        effect: .changes([.timeline: [.room(room), .event(room, event)]]))
                }
                try inner.runProjections([.perEvent, .perRoom], restrictedTo: .room(room))
            }
        }
    }
}

/// A per-room projection that writes each dirty room's event count with one keyed upsert, so the segment's cost is
/// the commit pipeline's and not a scan of the probe table.
private struct SegmentTotals: Projection {
    /// `ProbeSegmentTotals`.
    static let name = ProjectionName("ProbeSegmentTotals")
    /// Per room.
    static let stage = ProjectionStage.perRoom
    /// Items are timeline input.
    static let inputs: Set<InputKind> = [.timeline]
    /// Totals feed summaries.
    static let output = InputKind.summary

    /// Writes the number of dirty events of every dirty room.
    func apply(_ dirty: DirtySet, in txn: inout WriteTransaction) throws(StoreFailure) {
        let scopes = dirty.scopes(of: .timeline)
        for case .room(let room) in scopes {
            let events = scopes.count { scope in
                if case .event(room, _) = scope { true } else { false }
            }
            try txn.execute(ProbeTotalForce.room, Parameters(room.rawValue, Int64(events)), effect: .changes([.summary: [.room(room)]]))
        }
    }
    /// Writes nothing.
    func rebuild(_ scope: DirtyScope, in txn: inout WriteTransaction) throws(StoreFailure) {}
    /// An empty digest.
    func digest(_ scope: DirtyScope, from snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ProjectionDigest {
        ProjectionDigester().finish()
    }
    /// An empty digest.
    func storedDigest(_ scope: DirtyScope, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ProjectionDigest {
        ProjectionDigester().finish()
    }
}

/// One room of a segment.
private struct PlannedRoom {
    /// The room.
    let room: RoomId
    /// Its events.
    let events: [EventId]
}

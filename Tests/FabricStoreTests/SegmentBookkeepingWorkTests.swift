import FabricCore
import FabricStore
import FabricTestScratchTesting
import FabricTestStore
import Testing

/// The commit pipeline's bookkeeping across a sync segment, as counted work (DC 4.1, 6.4; docs/TESTING.md rule 4):
/// each room, or each part of an oversized room, is written inside its own savepoint with its projections run there,
/// and the dirty set, the projection backlog and the savepoint journal must handle that room's own marks only.
///
/// `WriteTransaction.bookkeepingVisits` counts the entries that bookkeeping handles one at a time. A room's run that
/// walked every mark of the transaction (the dirty set without its per-room index), a part's run that compared the
/// room's earlier marks with those each projection consumed (the bookkeeping before commit f7e97de2), or a savepoint
/// that copied the transaction's marks makes the segment quadratic, which the comparison of two segment sizes shows
/// as visits that grow faster than the segment.
@Suite(.scratchDirectory)
struct SegmentBookkeepingWorkTests {
    /// Events written in each room or part.
    static let eventsPerRoom = 10

    /// Segments of 100 and 1,000 isolated rooms of ten events each, every room projected inside its savepoint, cost
    /// bookkeeping visits at most linear in the rooms; the larger segment publishes 1,000 summary scopes and 11,000
    /// timeline scopes (a room scope and ten event scopes per room).
    @Test func isolatedRoomsCostBookkeepingLinearInTheSegment() async throws {
        // Arrange
        var commits: [Int: SegmentWork] = [:]

        // Act
        let verdict = try await WorkScaling.expectAtMostLinear(sizes: [100, 1_000], tolerance: 0) { rooms in
            let work = try await Self.commit(try SegmentPlan(rooms: rooms, eventsPerRoom: Self.eventsPerRoom))
            commits[rooms] = work
            return work.visits
        }

        // Assert
        #expect(verdict.violations == [], "\(verdict.samples)")
        #expect(commits[1_000]?.summaryScopes == 1_000)
        #expect(commits[1_000]?.timelineScopes == 1_000 * (1 + Self.eventsPerRoom))
    }

    /// One room applied in 100 and in 1,000 parts of ten events each, every part projected inside its savepoint (as
    /// the state parts of an oversized room are), costs bookkeeping visits at most linear in the parts; the larger
    /// one publishes 1 summary scope and 10,001 timeline scopes.
    @Test func partsOfOneRoomCostBookkeepingLinearInTheParts() async throws {
        // Arrange
        var commits: [Int: SegmentWork] = [:]

        // Act
        let verdict = try await WorkScaling.expectAtMostLinear(sizes: [100, 1_000], tolerance: 0) { parts in
            let work = try await Self.commit(try SegmentPlan(partsOfOneRoom: parts, eventsPerPart: Self.eventsPerRoom))
            commits[parts] = work
            return work.visits
        }

        // Assert
        #expect(verdict.violations == [], "\(verdict.samples)")
        #expect(commits[1_000]?.summaryScopes == 1)
        #expect(commits[1_000]?.timelineScopes == 1 + 1_000 * Self.eventsPerRoom)
    }

    /// A walk over the marks of 200 rooms that narrows its result to one room (the transaction's marks restricted to
    /// their kind, subtracted from an empty set, then one room's partition taken) still counts its walks in the
    /// transaction's bookkeeping visits, at least one visit per room for each of the two walks, though the set it
    /// returns holds one mark: the count lives in the transaction's tally, so no value built from its marks restarts it.
    @Test func walkOverEveryRoomNarrowedToOneRoomCountsEveryRoomItWalked() async throws {
        // Arrange
        let rooms = try (0..<200).map { try RoomId("!walked\($0):example.org") }
        let writer = try await StoreFixture.fresh().writer()

        // Act
        let walk = try await writer.write(.commandImport(StoreFixture.trace), context: StoreFixture.context) {
            txn throws(StoreFailure) in
            for room in rooms {
                try txn.execute(
                    ProbeInsert.item, Parameters(room.rawValue, "walked", Int64(1)), effect: .changes([.timeline: [.room(room)]]))
            }
            let before = txn.bookkeepingVisits
            let narrowed = txn.dirty.restricted(to: [.timeline], .everything).subtracting(DirtySet())
                .restricted(to: [.timeline], .room(rooms[0]))
            return NarrowedWalk(visits: txn.bookkeepingVisits - before, result: narrowed)
        }.value

        // Assert
        #expect(walk.result == DirtySet([.timeline: [.room(rooms[0])]]))
        #expect(walk.visits >= 2 * Int64(rooms.count), "\(walk.visits) visits")
    }

    /// Commits `plan` in one write transaction on a fresh store and returns the bookkeeping visits counted at the end
    /// of the body (after every room's own projection run) with the scopes the commit published.
    private static func commit(_ plan: SegmentPlan) async throws -> SegmentWork {
        let fixture = try StoreFixture.fresh()
        let writer = try await fixture.writer(registry: try ProjectionRegistry([PerEventProbe(), SegmentTotals()]))
        let committed = try await writer.write(.commandImport(StoreFixture.trace), context: StoreFixture.context) {
            txn throws(StoreFailure) in
            try plan.apply(in: &txn)
            return txn.bookkeepingVisits
        }
        return SegmentWork(
            visits: committed.value, summaryScopes: committed.record.changes.scopes(of: .summary).count,
            timelineScopes: committed.record.changes.scopes(of: .timeline).count)
    }
}

/// What one segment's commit cost and published.
private struct SegmentWork: Sendable, CustomStringConvertible {
    /// `WriteTransaction.bookkeepingVisits` at the end of the body.
    let visits: Int64
    /// Summary scopes the commit published.
    let summaryScopes: Int
    /// Timeline scopes the commit published.
    let timelineScopes: Int

    /// The counts, for failure messages.
    var description: String {
        "visits \(visits), summary \(summaryScopes), timeline \(timelineScopes)"
    }
}

/// What a narrowed walk over a transaction's marks counted and returned.
private struct NarrowedWalk: Sendable {
    /// `WriteTransaction.bookkeepingVisits` the walk added.
    let visits: Int64
    /// The one room's marks the walk returned.
    let result: DirtySet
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

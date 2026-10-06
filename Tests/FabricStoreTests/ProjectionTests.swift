import FabricCore
import FabricStore
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// The commit pipeline: dirty sets, stage order, savepoints and the projection registry (backbone 2.3, 2.7).
@Suite(.scratchDirectory)
struct ProjectionTests {
    /// A projection that marks an input consumed at an earlier stage would leave that stage's projection stale, so the
    /// commit pipeline throws `projectionOrder` naming the offender and the whole transaction rolls back, the body's
    /// row included (backbone 2.3).
    @Test func projectionMarkingEarlierStageThrows() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let registry = try ProjectionRegistry([PerEventProbe(), EarlierStageMarker()])
        let writer = try await fixture.writer(registry: registry)

        // Act
        let failure = await #expect(throws: StoreFailure.self) {
            try await writer.insertProbe(label: "body row")
        }

        // Assert
        #expect(failure == .projectionOrder(EarlierStageMarker.name))
        #expect(try await fixture.labels() == [])
    }

    /// The registry refuses a projection whose output another projection of the same stage consumes: projections of one
    /// stage have no order among them, so the consumer could run before its producer (backbone 2.3).
    @Test func registryRefusesAnOutputConsumedAtTheSameStage() {
        // Arrange
        let projections: [any Projection] = [RoomTotals(), SameStageSummaryConsumer()]

        // Act
        let failure = #expect(throws: ProjectionRegistryError.self) {
            _ = try ProjectionRegistry(projections)
        }

        // Assert
        #expect(failure == .outputConsumedAtOrBeforeItsStage(producer: RoomTotals.name, consumer: SameStageSummaryConsumer.name))
    }

    /// Projection names key logs, audits and `StoreFailure`, so the registry refuses two projections with one name.
    @Test func registryRefusesTwoProjectionsWithOneName() {
        // Arrange
        let projections: [any Projection] = [RoomTotals(), RoomTotals()]

        // Act
        let failure = #expect(throws: ProjectionRegistryError.self) {
            _ = try ProjectionRegistry(projections)
        }

        // Assert
        #expect(failure == .duplicateName(RoomTotals.name))
    }

    /// The commit record's dirty set holds both the body's marks and the projection's output marks, and a reader sees
    /// the projection's rows at the record's version (backbone 2.3, 2.5).
    @Test func committedRecordCarriesTheBodyMarksAndTheProjectionOutput() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let writer = try await fixture.writer(registry: try ProjectionRegistry([RoomTotals()]))
        let room = try RoomId("!counted:example.org")

        // Act
        let record = try await writer.insertProbe(room: room.rawValue, label: "a", amount: 5)
        let totals = try await fixture.readers().read { snapshot throws(StoreFailure) in
            try snapshot.query(ProbeTotals.stored, room.rawValue)
        }

        // Assert
        #expect(record.changes == DirtySet([.timeline: [.room(room)], .summary: [.room(room)]]))
        #expect(totals.value == [ProbeTotalRow(room: room.rawValue, total: 5)])
        #expect(totals.version == record.version)
    }

    /// An isolatable failure inside one room's savepoint rolls back that room's rows and dirty marks only; the other
    /// room's rows, marks and projection output commit (backbone 2.7).
    @Test func failedRoomSavepointDiscardsItsRowsAndMarksAndTheRestCommits() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let writer = try await fixture.writer(registry: try ProjectionRegistry([RoomTotals()]))
        let good = try RoomId("!good:example.org")
        let bad = try RoomId("!bad:example.org")

        // Act
        let committed = try await writer.write(.commandImport(StoreFixture.trace), context: StoreFixture.context) {
            txn throws(StoreFailure) -> StoreFailure? in
            try txn.isolated(.room(good)) { room throws(StoreFailure) in
                try room.execute(ProbeInsert.item, Parameters(good.rawValue, "good", Int64(2)), effect: .changes([.timeline: [.room(good)]]))
            }
            do throws(StoreFailure) {
                try txn.isolated(.room(bad)) { room throws(StoreFailure) in
                    try room.execute(ProbeInsert.item, Parameters(bad.rawValue, "bad", Int64(3)), effect: .changes([.timeline: [.room(bad)]]))
                    throw StoreFailure.constraint(ConstraintName(kind: .check, detail: "injected"))
                }
                return nil
            } catch {
                return error
            }
        }

        // Assert
        #expect(committed.value == .constraint(ConstraintName(kind: .check, detail: "injected")))
        #expect(committed.record.changes == DirtySet([.timeline: [.room(good)], .summary: [.room(good)]]))
        #expect(try await fixture.labels() == ["good"])
    }

    /// A savepoint rolled back inside another takes back only the marks it added: a mark the enclosing savepoint held
    /// before stays, the projection output and consumption made inside are discarded, so the commit-time run applies
    /// the kept room again and its total matches its committed rows (backbone 2.7).
    @Test func rolledBackNestedSavepointKeepsTheMarksHeldBeforeIt() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let writer = try await fixture.writer(registry: try ProjectionRegistry([RoomTotals()]))
        let kept = try RoomId("!kept:example.org")
        let discarded = try RoomId("!discarded:example.org")

        // Act
        let committed = try await writer.write(.commandImport(StoreFixture.trace), context: StoreFixture.context) {
            txn throws(StoreFailure) -> StoreFailure? in
            try txn.isolated(.room(kept)) { outer throws(StoreFailure) -> StoreFailure? in
                try outer.execute(ProbeInsert.item, Parameters(kept.rawValue, "kept", Int64(1)), effect: .changes([.timeline: [.room(kept)]]))
                do throws(StoreFailure) {
                    try outer.isolated(.room(discarded)) { inner throws(StoreFailure) in
                        try inner.execute(
                            ProbeInsert.item, Parameters(discarded.rawValue, "discarded", Int64(4)),
                            effect: .changes([.timeline: [.room(kept), .room(discarded)]]))
                        try inner.runProjections([.perRoom], restrictedTo: .everything)
                        throw StoreFailure.constraint(ConstraintName(kind: .check, detail: "injected"))
                    }
                    return nil
                } catch {
                    return error
                }
            }
        }
        let totals = try await fixture.readers().read { snapshot throws(StoreFailure) in
            try snapshot.query(ProbeTotals.stored, kept.rawValue) + snapshot.query(ProbeTotals.stored, discarded.rawValue)
        }

        // Assert
        #expect(committed.value == .constraint(ConstraintName(kind: .check, detail: "injected")))
        #expect(committed.record.changes == DirtySet([.timeline: [.room(kept)], .summary: [.room(kept)]]))
        #expect(totals.value == [ProbeTotalRow(room: kept.rawValue, total: 1)])
        #expect(try await fixture.labels() == ["kept"])
    }

    /// Projections run inside a room's savepoint consume that room's marks, so the commit-time run does not apply them
    /// a second time.
    @Test func roomProjectionsRunInsideTheSavepointAreNotRunAgainAtCommit() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let counter = ApplyCounter()
        let writer = try await fixture.writer(registry: try ProjectionRegistry([counter]))
        let room = try RoomId("!once:example.org")

        // Act
        _ = try await writer.write(.commandImport(StoreFixture.trace), context: StoreFixture.context) { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { inner throws(StoreFailure) in
                try inner.execute(ProbeInsert.item, Parameters(room.rawValue, "x", Int64(1)), effect: .changes([.timeline: [.room(room)]]))
                try inner.runProjections([.perEvent, .perRoom], restrictedTo: .room(room))
            }
        }

        // Assert
        #expect(counter.applied == [DirtySet([.timeline: [.room(room)]])])
    }

    /// A room run in parts applies each projection to the marks the room added since its previous run only, and the
    /// commit-time run finds nothing left of the room.
    @Test func secondRunOfARoomAppliesOnlyTheMarksAddedSinceTheFirst() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let counter = ApplyCounter()
        let writer = try await fixture.writer(registry: try ProjectionRegistry([counter]))
        let room = try RoomId("!parted:example.org")
        let first = try EventId("$first")
        let second = try EventId("$second")

        // Act
        _ = try await writer.write(.commandImport(StoreFixture.trace), context: StoreFixture.context) { txn throws(StoreFailure) in
            for event in [first, second] {
                try txn.isolated(.room(room)) { inner throws(StoreFailure) in
                    try inner.execute(
                        ProbeInsert.item, Parameters(room.rawValue, event.rawValue, Int64(1)),
                        effect: .changes([.timeline: [.room(room), .event(room, event)]]))
                    try inner.runProjections([.perEvent, .perRoom], restrictedTo: .room(room))
                }
            }
        }

        // Assert
        #expect(counter.applied == [DirtySet([.timeline: [.room(room), .event(room, first)]]), DirtySet([.timeline: [.event(room, second)]])])
    }

    /// The commit-time run applies what no room run took: a mark recorded in a room after that room's run and the marks
    /// of a room that never ran, and nothing the room run already applied.
    @Test func commitRunAppliesTheMarksLeftAfterRoomRunsOnly() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let counter = ApplyCounter()
        let writer = try await fixture.writer(registry: try ProjectionRegistry([counter]))
        let projected = try RoomId("!projected:example.org")
        let other = try RoomId("!other:example.org")
        let late = try EventId("$late")

        // Act
        _ = try await writer.write(.commandImport(StoreFixture.trace), context: StoreFixture.context) { txn throws(StoreFailure) in
            try txn.isolated(.room(projected)) { inner throws(StoreFailure) in
                try inner.execute(ProbeInsert.item, Parameters(projected.rawValue, "early", Int64(1)), effect: .changes([.timeline: [.room(projected)]]))
                try inner.runProjections([.perEvent, .perRoom], restrictedTo: .room(projected))
                try inner.execute(
                    ProbeInsert.item, Parameters(projected.rawValue, "late", Int64(1)), effect: .changes([.timeline: [.event(projected, late)]]))
            }
            try txn.execute(ProbeInsert.item, Parameters(other.rawValue, "other", Int64(1)), effect: .changes([.timeline: [.room(other)]]))
        }

        // Assert
        #expect(counter.applied == [DirtySet([.timeline: [.room(projected)]]), DirtySet([.timeline: [.event(projected, late), .room(other)]])])
    }

    /// A projection that fails inside a room's savepoint consumes nothing: the marks its stage took, recorded before the
    /// savepoint, go back to the stage, so the commit-time run applies them.
    @Test func failedRoomRunGivesItsMarksBackToTheCommitRun() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let projection = FailingOnceCounter()
        let writer = try await fixture.writer(registry: try ProjectionRegistry([projection]))
        let room = try RoomId("!retried:example.org")

        // Act
        let committed = try await writer.write(.commandImport(StoreFixture.trace), context: StoreFixture.context) {
            txn throws(StoreFailure) -> StoreFailure? in
            try txn.execute(ProbeInsert.item, Parameters(room.rawValue, "x", Int64(1)), effect: .changes([.timeline: [.room(room)]]))
            do throws(StoreFailure) {
                try txn.isolated(.room(room)) { inner throws(StoreFailure) in
                    try inner.runProjections([.perRoom], restrictedTo: .room(room))
                }
                return nil
            } catch {
                return error
            }
        }

        // Assert
        #expect(committed.value == .constraint(ConstraintName(kind: .check, detail: "first apply fails")))
        #expect(projection.attempts == 2)
        #expect(projection.applied == [DirtySet([.timeline: [.room(room)]])])
    }

    /// A write with the `bookkeeping` effect commits its row but marks nothing, so its record has an empty dirty set
    /// and no subscriber receives it.
    @Test func bookkeepingWritesPublishNoChanges() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let feed = ChangeFeed()
        let subscription = feed.subscribe(Set(InputKind.allCases))
        let writer = try await fixture.writer(feed: feed)

        // Act
        let record = try await writer.write(.commandImport(StoreFixture.trace), context: StoreFixture.context) { txn throws(StoreFailure) in
            try txn.execute(ProbeInsert.item, Parameters("!r:example.org", "bookkeeping", Int64(1)), effect: .bookkeeping)
        }.record

        // Assert
        #expect(record.changes.isEmpty)
        #expect(subscription.drain() == [])
        #expect(try await fixture.labels() == ["bookkeeping"])
    }
}

/// A per-room projection that consumes `summary`, which `RoomTotals` writes at the same stage.
private struct SameStageSummaryConsumer: Projection {
    /// `ProbeSameStageSummaryConsumer`.
    static let name = ProjectionName("ProbeSameStageSummaryConsumer")
    /// Per room.
    static let stage = ProjectionStage.perRoom
    /// Summaries.
    static let inputs: Set<InputKind> = [.summary]
    /// Unread counts.
    static let output = InputKind.unreadCounts

    /// Writes nothing.
    func apply(_ dirty: DirtySet, in txn: inout WriteTransaction) throws(StoreFailure) {}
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

/// A per-room projection that records the dirty sets it is applied to.
private final class ApplyCounter: Projection {
    /// `ProbeApplyCounter`.
    static let name = ProjectionName("ProbeApplyCounter")
    /// Per room.
    static let stage = ProjectionStage.perRoom
    /// Timeline.
    static let inputs: Set<InputKind> = [.timeline]
    /// Summaries.
    static let output = InputKind.summary

    /// The dirty sets seen, in order.
    private let seen = Mutex<[DirtySet]>([])

    /// The dirty sets seen so far.
    var applied: [DirtySet] { seen.withLock { $0 } }

    /// Records the call.
    func apply(_ dirty: DirtySet, in txn: inout WriteTransaction) throws(StoreFailure) {
        seen.withLock { $0.append(dirty) }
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

/// A per-room projection whose first apply throws and whose later applies record the dirty sets they receive.
private final class FailingOnceCounter: Projection {
    /// `ProbeFailingOnceCounter`.
    static let name = ProjectionName("ProbeFailingOnceCounter")
    /// Per room.
    static let stage = ProjectionStage.perRoom
    /// Timeline.
    static let inputs: Set<InputKind> = [.timeline]
    /// Summaries.
    static let output = InputKind.summary

    /// The number of applies so far and the dirty sets of the successful ones, in order.
    private let state = Mutex<FailingOnceState>(FailingOnceState())

    /// Every apply, the failed one included.
    var attempts: Int { state.withLock { $0.attempts } }

    /// The dirty sets of the successful applies.
    var applied: [DirtySet] { state.withLock { $0.applied } }

    /// Throws on the first call and records every later one.
    func apply(_ dirty: DirtySet, in txn: inout WriteTransaction) throws(StoreFailure) {
        let attempt = state.withLock { state in
            state.attempts += 1
            if state.attempts > 1 {
                state.applied.append(dirty)
            }
            return state.attempts
        }
        guard attempt > 1 else {
            throw .constraint(ConstraintName(kind: .check, detail: "first apply fails"))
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

/// What `FailingOnceCounter` has seen.
private struct FailingOnceState {
    /// Every apply so far.
    var attempts = 0
    /// The dirty sets of the successful applies.
    var applied: [DirtySet] = []
}

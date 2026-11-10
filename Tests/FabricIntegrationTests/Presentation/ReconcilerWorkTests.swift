import FabricCore
import FabricNotify
import FabricTestDoubles
import FabricTestScratchTesting
import FabricTestStore
import FabricTestTime
import Testing

/// The poster's work as counts (PN 1.8.3, 1.3.5, 1.15; PLAN W8.1; docs/TESTING.md rule 4), measured with the in-memory
/// recording presenter: a pass reads the live rows' headers in one snapshot and the planned adds' payloads in another,
/// gives each planned add to the presenter once and records the pass in one transaction; a pass with nothing to do
/// records nothing; a pass's record commit, held, holds back no later pass's adds (BB-A23); and a new owner's
/// preparation reads the pending rows alone, never the delivered backlog, since it prepares before it owns (backbone
/// 9.1 handover).
@Suite(.scratchDirectory, .scenarioAudit)
struct ReconcilerWorkTests {
    /// The other member.
    static let bob = try! UserId("@bob:example.org")
    /// A direct room.
    static let room = try! RoomId("!dm:example.org")

    /// Each of 40 passes after 20 new messages adds those 20, reads two snapshots and records them in exactly one
    /// transaction: 800 adds in all, 40 record transactions.
    @Test func passesAfterTwentyNewMessagesEachAddThemAndRecordInOneTransaction() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.reconciler.prepare()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        var added: [Int] = []
        var snapshots: [Int] = []
        var commits: [Int] = []

        // Act
        for round in 0..<40 {
            try await fixture.sync(Self.room, (0..<20).map { .text("$r\(round)m\($0)", from: Self.bob, "message \($0)") })
            let before = await fixture.reconciler.work
            let outcome = try await fixture.reconciler.pass()
            let after = await fixture.reconciler.work
            added.append(outcome.added.count)
            snapshots.append(after.snapshots - before.snapshots)
            commits.append(after.recordCommits - before.recordCommits)
        }
        let delivered = try fixture.center.state().delivered.count

        // Assert
        #expect(added == Array(repeating: 20, count: 40))
        #expect(snapshots == Array(repeating: 2, count: 40))
        #expect(commits == Array(repeating: 1, count: 40))
        #expect(delivered == 800)
        await fixture.release()
    }

    /// BB-A23's held commit (PN 1.15, CR-W13-99): a slow power-safe record commit delays only the record, never the next
    /// adds. The loop's pass adds a first message and is held in that add while twenty more are committed, then its record
    /// commit is held at a gate no clock opens. With the commit held, the loop's next pass (after its 50 ms of
    /// coalescing) adds the twenty, leaves the first, whose record is still to commit, alone, and its own record waits
    /// for its turn behind the held one, not at the commit: 21 adds, one record at the commit and held, nothing
    /// recorded. Opened, the two records commit in turn, each pass's in a commit of its own, and every row is delivered,
    /// each added once.
    @Test func nextPassAddsWhileTheRecordCommitOfThePassBeforeIsHeld() async throws {
        // Arrange
        let gate = ClockFreeLatch()
        let fixture = try await PosterFixture.make(recordGate: gate)
        try await fixture.reconciler.prepare()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        let reconciler = fixture.reconciler
        let loop = fixture.time.activity.root("notify.reconcile.test") { try? await reconciler.run() }
        await fixture.time.settle()
        let addHold = await fixture.presenter.holdNextAdd()
        try await fixture.sync(Self.room, [.text("$first", from: Self.bob, "first")])
        await fixture.time.settle()
        await fixture.time.advance(by: PresentationReconciler.coalescing)
        await addHold.reached()
        try await fixture.sync(Self.room, (0..<20).map { .text("$next\($0)", from: Self.bob, "next \($0)") })
        addHold.release()
        await gate.untilHeld(atLeast: 1)

        // Act
        await fixture.time.settle()
        await fixture.time.advance(by: PresentationReconciler.coalescing)
        let addedWhileHeld = try fixture.center.state().adds.count
        let recordsHeld = gate.heldCount
        let recordsAtTheCommitWhileHeld = gate.arrivalCount
        let deliveredWhileHeld = try await fixture.presented().filter { $0.row.state == .delivered }.count
        gate.open()
        await fixture.time.settle()
        let recordCommits = gate.arrivalCount
        let adds = try fixture.center.state().adds
        let delivered = try await fixture.presented().filter { $0.row.state == .delivered }.count
        loop.cancel()
        await loop.value

        // Assert
        #expect(addedWhileHeld == 21)
        #expect(recordsHeld == 1)
        #expect(recordsAtTheCommitWhileHeld == 1)
        #expect(deliveredWhileHeld == 0)
        #expect(recordCommits == 2)
        #expect(adds.count == 21)
        #expect(Set(adds.map(\.request.identifier)).count == 21)
        #expect(delivered == 21)
        await fixture.release()
    }

    /// With 50 and then 500 notifications delivered and recorded, a pass adds, removes and records nothing, writes no
    /// transaction, and reads the live rows in steps at most linear in them (within one step per row of the larger
    /// list, for the B-tree levels it gains).
    @Test func passOverDeliveredNotificationsChangesNothingInStepsLinearInTheLiveRows() async throws {
        // Arrange
        let fixtures = [50: try await Self.delivered(50), 500: try await Self.delivered(500)]
        var touched: [Int: Int] = [:]
        var commits: [Int: Int] = [:]

        // Act
        let verdict = try await WorkScaling.expectAtMostLinear(sizes: [50, 500], tolerance: 500) { count in
            let fixture = try #require(fixtures[count])
            let before = await fixture.reconciler.work
            let outcome = try await fixture.reconciler.pass()
            let after = await fixture.reconciler.work
            touched[count] = outcome.added.count + (outcome.plan?.removals.count ?? 0) + outcome.recorded
            commits[count] = after.recordCommits - before.recordCommits
            return after.snapshotSteps - before.snapshotSteps
        }
        let delivered = try #require(fixtures[500]).center.state().delivered.count
        for fixture in fixtures.values {
            await fixture.release()
        }

        // Assert
        #expect(verdict.violations == [], "\(verdict.samples)")
        #expect(touched == [50: 0, 500: 0])
        #expect(commits == [50: 0, 500: 0])
        #expect(delivered == 500)
    }

    /// New owners of stores with 100 and then 1,000 notifications delivered and none pending prepare in the same
    /// SQLite steps (preparing reads the pending rows alone, PN 1.3.5), each in one snapshot, and every notification
    /// stays delivered.
    @Test func preparationReadsThePendingRowsAloneWhateverIsDelivered() async throws {
        // Arrange
        var owners: [Int: PosterFixture] = [:]
        for count in [100, 1_000] {
            owners[count] = try await Self.delivered(count).reopened()
        }
        var snapshots: [Int: Int] = [:]

        // Act
        let verdict = try await WorkScaling.expectIndependent(sizes: [100, 1_000], tolerance: 2) { count in
            let owner = try #require(owners[count])
            try await owner.reconciler.prepare()
            let work = await owner.reconciler.work
            snapshots[count] = work.snapshots
            return work.snapshotSteps
        }
        let delivered = try owners.mapValues { try $0.center.state().delivered.count }
        for owner in owners.values {
            await owner.release()
        }

        // Assert
        #expect(verdict.violations == [], "\(verdict.samples)")
        #expect(snapshots == [100: 1, 1_000: 1])
        #expect(delivered == [100: 100, 1_000: 1_000])
    }

    /// A store with `count` messages in the direct room, every notification added and recorded.
    static func delivered(_ count: Int) async throws -> PosterFixture {
        let fixture = try await PosterFixture.make()
        try await fixture.createRoom(room, members: [bob])
        for batch in stride(from: 0, to: count, by: 50) {
            try await fixture.sync(room, (batch..<min(batch + 50, count)).map { .text("$d\($0)", from: bob, "message \($0)") })
        }
        while try await fixture.reconciler.pass().next == .immediately {}
        return fixture
    }
}

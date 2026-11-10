import FabricCore
import FabricNotify
import FabricSQLite
import FabricTestDoubles
import FabricTestScratchTesting
import FabricTestStore
import FabricTestTime
import Testing

/// The poster's work as counts (PN 1.8.3, 1.3.5, 1.15; PLAN W8.1; docs/TESTING.md rule 4), measured with the in-memory
/// recording presenter: a pass reads the live rows' headers in one snapshot and the planned adds' payloads in another,
/// gives each planned add to the presenter once and records the pass in one transaction, which makes no sync of its own
/// (BB-A23); a pass started while another is held in its record waits for it; a pass with nothing to do records
/// nothing; and a new owner's preparation reads the pending rows alone, never the delivered backlog, since it prepares
/// before it owns (backbone 9.1 handover).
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

    /// BB-A23's poster (PN 1.8.3, 1.15; CR-W13-173): the record never holds the owner's writer through an fsync, the
    /// part of a commit attack X2's parallel writers stretch (F4: p95 92 ms). Read from the test VFS's sync ledger inside
    /// the writer: in each of three rounds the sync's commit of twenty messages syncs the log once in full, as every
    /// commit that decides adds does, and the pass that adds the twenty and records them in its one transaction syncs
    /// nothing at all, so no batch committed behind a record, and no pass after it, waits for a sync of the record's.
    @Test func eachPassRecordsWithoutASyncWhileTheBatchThatDecidedItsAddsSyncsTheLog() async throws {
        // Arrange
        let fixture = try await PosterFixture.make(observed: true)
        let world = try #require(fixture.world)
        try await fixture.reconciler.prepare()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        var batchSyncs: [[String]] = []
        var passSyncs: [[String]] = []
        var added: [Int] = []
        var commits: [Int] = []

        // Act
        for round in 0..<3 {
            let beforeBatch = world.ledger
            try await fixture.sync(Self.room, (0..<20).map { .text("$s\(round)m\($0)", from: Self.bob, "message \($0)") })
            let beforePass = world.ledger
            let before = await fixture.reconciler.work
            let outcome = try await fixture.reconciler.pass()
            let after = await fixture.reconciler.work
            batchSyncs.append(beforePass.since(beforeBatch).syncs.map(Self.describe))
            passSyncs.append(world.ledger.since(beforePass).syncs.map(Self.describe))
            added.append(outcome.added.count)
            commits.append(after.recordCommits - before.recordCommits)
        }

        // Assert
        #expect(batchSyncs == Array(repeating: ["wal full"], count: 3))
        #expect(passSyncs == Array(repeating: [], count: 3))
        #expect(added == [20, 20, 20])
        #expect(commits == [1, 1, 1])
        await fixture.release()
    }

    /// Passes never overlap, record included (PN 1.8.3), so no pass plans while the adds of another are unrecorded. A
    /// first pass adds a message and is held in its record before the commit; meanwhile the user dismisses that
    /// notification and a second message is committed. A second pass started then waits for the first: it takes no
    /// snapshot and adds nothing while the record is held. Once the record has committed, it finds the first row
    /// delivered and no longer listed, and records its dismissal: the dismissed notification is added once in all,
    /// never again with its sound, and only the second message is added beside it.
    @Test func passStartedWhileARecordIsHeldWaitsForItSoANotificationDismissedMeanwhileIsNeverAddedAgain() async throws {
        // Arrange
        let gate = ClockFreeLatch()
        let fixture = try await PosterFixture.make(recordGate: gate)
        try await fixture.reconciler.prepare()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        let reconciler = fixture.reconciler
        try await fixture.sync(Self.room, [.text("$first", from: Self.bob, "first")])
        let first = try await fixture.identifier(of: try EventId("$first"), in: Self.room)
        let firstPass = fixture.time.activity.root("notify.reconcile.first") { try? await reconciler.pass() }
        await gate.untilHeld(atLeast: 1)
        try fixture.center.dismiss(first)
        try await fixture.sync(Self.room, [.text("$second", from: Self.bob, "second")])
        let second = try await fixture.identifier(of: try EventId("$second"), in: Self.room)
        let snapshotsBefore = await reconciler.work.snapshots

        // Act
        let secondPass = fixture.time.activity.root("notify.reconcile.second") { try? await reconciler.pass() }
        await fixture.time.settle()
        let snapshotsWhileHeld = await reconciler.work.snapshots - snapshotsBefore
        let addsWhileHeld = try fixture.center.state().adds.map(\.request.identifier)
        gate.open()
        _ = await firstPass.value
        _ = await secondPass.value
        let adds = try fixture.center.state().adds.map(\.request.identifier)
        let states = [try await fixture.row(first)?.state, try await fixture.row(second)?.state]

        // Assert
        #expect(snapshotsWhileHeld == 0)
        #expect(addsWhileHeld == [first])
        #expect(adds == [first, second])
        #expect(states == [.dismissed, .delivered])
        await fixture.release()
    }

    /// `<role> <strength>` of a ledger sync.
    private static func describe(_ event: SQLiteIOEvent) -> String {
        guard case .sync(let flags) = event.operation else {
            return "\(event.role) not a sync"
        }
        return "\(event.role) \(flags.strength)"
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

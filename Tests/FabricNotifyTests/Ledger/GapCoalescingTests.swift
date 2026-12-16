import FabricCore
import FabricNotify
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// PN-T23: gap work follows its intent through coalescing (PN 1.7.7 rules 1 and 5, R3-INTEGRITY-04).
@Suite(.scratchDirectory)
struct GapCoalescingTests {
    /// The sender.
    static let alice = try! UserId("@alice:example.org")
    /// The room.
    static let room = try! RoomId("!coalesce:example.org")

    /// A room whose limited sync left a gap with work, and the gap.
    static func roomWithWork(_ fixture: LedgerFixture) async throws -> GapID {
        try await fixture.createRoom(room, members: [alice, try UserId("@bob:example.org")])
        try await fixture.sync(room, [.text("$newest", from: alice, "newest")], limited: true, origin: LedgerOrigins.live())
        return try #require(try await fixture.gaps(room).first)
    }

    /// The deleted gap's work row is re-pointed to the surviving gap and keeps its own `intent_id`, so the intent's
    /// assignment names the survivor on its next page; a page that was in flight against the deleted gap finds its
    /// site gone, and the next page into the survivor places events that become candidates.
    @Test func gapWorkFollowsItsIntentThroughCoalescing() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        let survivor = try await Self.roomWithWork(fixture)
        try await fixture.runWorkJob()
        let survivorWork = try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.gapWork(in: snapshot) }
        try await fixture.write(.commandImport(.random())) { txn throws(StoreFailure) in
            try txn.execute(TestWorkDelete.all, NoBindings(), effect: .bookkeeping)
        }
        let deleted = try await fixture.insertGap(Self.room, after: survivor, marked: .timeline)
        let work = try #require(try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.gapWork(in: snapshot) }.first)
        try await fixture.runWorkJob()
        let beforeAssignment = try await fixture.assignment(work.intent)

        // Act
        try await fixture.coalesce(Self.room, survivor: survivor, deleted: deleted)
        let stale = try await fixture.write(LedgerOrigins.gapFill) { txn throws(StoreFailure) in
            let batch = try! ServerOrderedBatch(room: Self.room, events: [TestEvent.text("$late", from: Self.alice, "late").batch], arrival: .pagination, edges: .page)
            return try TimelineMerge.apply(batch, at: .gap(deleted, .backward), evidence: .paginationResponse(end: try! PaginationToken("e"), bound: .toBounded), in: &txn)
        }
        let afterAssignment = try await fixture.assignment(work.intent)
        try await fixture.page(Self.room, gap: survivor, [.text("$filled", from: Self.alice, "filled", age: 60_000)], closing: false, origin: LedgerOrigins.gapFill)
        let rows = try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.gapWork(in: snapshot) }
        let filled = try await fixture.candidate(Self.room, try EventId("$filled"))

        // Assert
        #expect(survivorWork.count == 1)
        #expect(beforeAssignment == .assigned(gap: deleted, priority: work.priority))
        #expect(stale == .siteGone(deleted))
        #expect(afterAssignment == .assigned(gap: survivor, priority: work.priority))
        #expect(rows.map(\.intent) == [work.intent])
        #expect(rows.first?.pagesDone == 1)
        #expect(try await fixture.intentExists(work.intent))
        #expect(filled != nil)
        await fixture.release()
    }

    /// When both gaps had work, exactly one row survives: the more urgent priority (on a tie the older origin)
    /// keeps its own intent ID, priority and pages; the other intent finds no row and ends; no row without a live
    /// intent remains.
    @Test(arguments: [UInt64(1), 2, 3, 4, 5, 6])
    func bothRowsMergeIntoOneThatKeepsItsIntent(seed: UInt64) async throws {
        // Arrange
        var generator = SplitMix64(seed: seed)
        let fixture = try await LedgerFixture.make()
        let survivor = try await Self.roomWithWork(fixture)
        let deleted = try await fixture.insertGap(Self.room, after: survivor, marked: .timeline)
        try await fixture.runWorkJob()
        let priorities = [GapPriority.twoMemberRoom, .highlightInBatch, .other, .deep]
        let olderPriority = try #require(priorities.randomElement(using: &generator))
        let newerPriority = try #require(priorities.randomElement(using: &generator))
        try await fixture.write(.commandImport(.random())) { txn throws(StoreFailure) in
            try txn.execute(TestWorkPriority.ofGap, Parameters(olderPriority, survivor), effect: .bookkeeping)
            try txn.execute(TestWorkPriority.ofGap, Parameters(newerPriority, deleted), effect: .bookkeeping)
        }
        let before = try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.gapWork(in: snapshot) }
        let older = try #require(before.first { $0.gap == survivor })
        let newer = try #require(before.first { $0.gap == deleted })
        let expectedKept = newer.priority < older.priority ? newer : older
        let expectedDropped = expectedKept == older ? newer : older

        // Act
        try await fixture.coalesce(Self.room, survivor: survivor, deleted: deleted)
        let after = try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.gapWork(in: snapshot) }
        let keptAssignment = try await fixture.assignment(expectedKept.intent)
        let droppedAssignment = try await fixture.assignment(expectedDropped.intent)

        // Assert
        #expect(after.count == 1)
        #expect(after.first?.intent == expectedKept.intent)
        #expect(after.first?.priority == expectedKept.priority)
        #expect(after.first?.gap == survivor)
        #expect(keptAssignment == .assigned(gap: survivor, priority: expectedKept.priority))
        #expect(droppedAssignment == .ended)
        await fixture.release()
    }

    /// A gap DC closes deletes its work in the same transaction, so its intent ends.
    @Test func closedGapEndsItsWork() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        let gap = try await Self.roomWithWork(fixture)
        let work = try #require(try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.gapWork(in: snapshot) }.first)

        // Act
        try await fixture.page(Self.room, gap: gap, [.text("$all", from: Self.alice, "all", age: 60_000)], closing: true, origin: LedgerOrigins.gapFill)
        let assignment = try await fixture.assignment(work.intent)
        let rows = try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.gapWork(in: snapshot) }

        // Assert
        #expect(assignment == .ended)
        #expect(rows.isEmpty)
        await fixture.release()
    }
}

/// Deletes every gap-work row (a test's setup of a survivor without work).
enum TestWorkDelete: StoreStatement {
    /// Every row.
    case all

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString { "DELETE FROM notify_gap_work" }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}

/// Sets a work row's priority.
enum TestWorkPriority: StoreStatement {
    /// By gap.
    case ofGap

    /// Priority and gap.
    typealias Bindings = Parameters<GapPriority, GapID>

    /// The SQL.
    var sql: StaticString { "UPDATE notify_gap_work SET priority = ?1 WHERE gap_id = ?2" }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}

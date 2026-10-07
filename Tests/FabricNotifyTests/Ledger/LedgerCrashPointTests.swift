import FabricCore
import FabricNotify
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import Testing

/// The ledger's kill points of PN 4.3 that PN-S7 and PN-S59 drive through `FabricHost`'s `crashAt`: a child process
/// started with the point armed dies there, and what it left is what the next owner finds.
@Suite(.scratchDirectory)
struct LedgerCrashPointTests {
    /// `notify.everyCatchUpApply` kills every process instance started with it inside the catch-up segment's
    /// transaction, so no instance commits the segment: neither its candidate nor its episode exists afterwards.
    @Test(.timeLimit(.minutes(3)))
    func catchUpApplyKillsEveryInstanceBeforeTheSegmentCommits() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "catch-up-crash")
        let fixture = try await LedgerFixture.create(at: root)
        try await fixture.createRoom(LedgerChild.room, members: [LedgerChild.alice, try UserId("@bob:example.org")])
        await fixture.release()

        // Act
        let first = try await LedgerChild.run(.catchUpSegment, root: root, crashRule: "notify.everyCatchUpApply")
        let second = try await LedgerChild.run(.catchUpSegment, root: root, crashRule: "notify.everyCatchUpApply")
        let next = try await LedgerFixture.adopt(root)
        let candidates = try await next.candidates(LedgerChild.room)
        let episodes = try await next.read { snapshot throws(StoreFailure) in try LedgerInspection.episodes(in: snapshot) }

        // Assert
        #expect(first.wasKilled)
        #expect(second.wasKilled)
        #expect(!first.finished && !second.finished)
        #expect(candidates.isEmpty)
        #expect(episodes.isEmpty)
        await next.release()
    }

    /// An owner killed at `notify.afterGapWorkBeforeFill` dies with the gap's work committed and its page not yet
    /// requested; the next owner's intent is assigned the same gap at the same priority.
    @Test(.timeLimit(.minutes(3)))
    func killAfterTheGapWorkBeforeTheFillKeepsTheWorkForTheNextOwner() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "gap-work-crash")
        let fixture = try await LedgerFixture.create(at: root)
        try await fixture.createRoom(LedgerChild.room, members: [LedgerChild.alice, try UserId("@bob:example.org")])
        try await fixture.sync(LedgerChild.room, [.text("$newest", from: LedgerChild.alice, "newest")], limited: true, origin: LedgerOrigins.live())
        let gap = try #require(try await fixture.gaps(LedgerChild.room).first)
        try await fixture.runWorkJob()
        let work = try #require(try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.gapWork(in: snapshot) }.first)
        await fixture.release()

        // Act
        let child = try await LedgerChild.run(.gapAssignment, root: root, crashRule: "notify.afterGapWorkBeforeFill")
        let next = try await LedgerFixture.adopt(root)
        let rows = try await next.read { snapshot throws(StoreFailure) in try LedgerInspection.gapWork(in: snapshot) }
        let intentAlive = try await next.intentExists(work.intent)
        let assignment = try await next.assignment(work.intent)

        // Assert
        #expect(child.wasKilled)
        #expect(!child.finished)
        #expect(rows.map(\.intent) == [work.intent])
        #expect(rows.first?.pagesDone == 0)
        #expect(intentAlive)
        #expect(assignment == .assigned(gap: gap, priority: work.priority))
        await next.release()
    }
}

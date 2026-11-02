import FabricCore
import FabricNotify
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import Foundation
import Testing

/// The ledger's kill points of PN 4.3 (PN-S59, and the gap work PN-S7 kills after), each killed in process: an owner
/// runs in a crash-world incarnation that a `halt` rule kills at the point (docs/TESTING.md rule 5), and the next owner
/// opens what the kill left, as a process opening the store after a real kill would find it. PN-S7's whole kill, with
/// the poster, is `PresentationCrashPointTests`.
@Suite(.scratchDirectory)
struct LedgerCrashPointTests {
    /// The room the scenarios work in.
    static let room = try! RoomId("!crash:example.org")
    /// The room's other member, who sends every message.
    static let alice = try! UserId("@alice:example.org")

    /// `notify.everyCatchUpApply` kills every owner that applies the catch-up segment, inside the segment's
    /// transaction: two owners in a row die there, neither commits the segment, and the third finds neither its
    /// candidate nor its episode and the store's commit sequence where the creation left it.
    @Test func catchUpApplyKillsEveryInstanceBeforeTheSegmentCommits() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "catch-up-crash")
        let fixture = try await LedgerFixture.create(at: root)
        try await fixture.createRoom(Self.room, members: [Self.alice, try UserId("@bob:example.org")])
        let before = try await fixture.clocks().commit
        await fixture.release()
        let world = try CrashWorld(root: root)
        let rule = CrashScopeRule(name: "notify.everyCatchUpApply", match: .every, action: .halt)

        // Act
        let first = try await world.run(rules: [rule]) { process in try await Self.applyCatchUp(process) }
        let second = try await world.run(rules: [rule]) { process in try await Self.applyCatchUp(process) }
        let next = try await LedgerFixture.adopt(root)
        let candidates = try await next.candidates(Self.room)
        let episodes = try await next.read { snapshot throws(StoreFailure) in try LedgerInspection.episodes(in: snapshot) }
        let after = try await next.clocks().commit

        // Assert
        #expect(first.end.boundaryName == "notify.everyCatchUpApply")
        #expect(second.end.boundaryName == "notify.everyCatchUpApply")
        #expect(candidates.isEmpty)
        #expect(episodes.isEmpty)
        #expect(after == before)
        await next.release()
    }

    /// An owner killed at `notify.afterGapWorkBeforeFill` dies with the gap's work committed and its page not yet
    /// requested; the next owner's intent is assigned the same gap at the same priority.
    @Test func killAfterTheGapWorkBeforeTheFillKeepsTheWorkForTheNextOwner() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "gap-work-crash")
        let fixture = try await LedgerFixture.create(at: root)
        try await fixture.createRoom(Self.room, members: [Self.alice, try UserId("@bob:example.org")])
        try await fixture.sync(Self.room, [.text("$newest", from: Self.alice, "newest")], limited: true, origin: LedgerOrigins.live())
        let gap = try #require(try await fixture.gaps(Self.room).first)
        try await fixture.runWorkJob()
        let work = try #require(try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.gapWork(in: snapshot) }.first)
        await fixture.release()
        let world = try CrashWorld(root: root)
        let rule = CrashScopeRule(name: "notify.afterGapWorkBeforeFill", match: .every, action: .halt)

        // Act
        let killed = try await world.run(rules: [rule]) { process in
            let owner = try await LedgerFixture.adopt(process.incarnation.root)
            process.onEnd { await owner.release() }
            return try await owner.assignment(work.intent)
        }
        let next = try await LedgerFixture.adopt(root)
        let rows = try await next.read { snapshot throws(StoreFailure) in try LedgerInspection.gapWork(in: snapshot) }
        let intentAlive = try await next.intentExists(work.intent)
        let assignment = try await next.assignment(work.intent)

        // Assert
        #expect(killed.end.boundaryName == "notify.afterGapWorkBeforeFill")
        #expect(rows.map(\.intent) == [work.intent])
        #expect(rows.first?.pagesDone == 0)
        #expect(intentAlive)
        #expect(assignment == .assigned(gap: gap, priority: work.priority))
        await next.release()
    }

    /// Opens the store of `process` and applies a catch-up segment with one message of the room.
    private static func applyCatchUp(_ process: CrashProcess) async throws {
        let owner = try await LedgerFixture.adopt(process.incarnation.root)
        process.onEnd { await owner.release() }
        try await owner.sync(Self.room, [.text("$caught", from: Self.alice, "caught", age: 7_200_000)], origin: LedgerOrigins.catchUp())
    }
}

/// The boundary name of a crash-world run's end.
extension CrashRunEnd {
    /// The name of the point that killed the incarnation; absent when it survived.
    var boundaryName: String? {
        switch self {
        case .survived: nil
        case .killed(let boundary): boundary.point.name
        }
    }
}

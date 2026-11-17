import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// A store counted under the rule before the owner's report R18 (every thread's replies in the room's total) is
/// recounted under today's rule once, at the first drain of a build that has it, without waiting for anything to
/// happen in its rooms; a later drain recounts nothing.
@Suite(.scratchDirectory)
struct UnreadRuleRevisionTests {
    /// The room every test uses.
    static let room = try! RoomId("!rule:example.org")

    /// A room held unread only by Alice's reply in her own thread, as an older build stored it (its total counts the
    /// reply, and it has no followed threads' row): the first drain names it for the recount, and the recount leaves
    /// its total at the main timeline's count with no new event.
    @Test func aStoreCountedUnderTheOldRuleShowsTheNewTotalAfterItsFirstDrain() async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)
        try await fixture.sync(
            Self.room, [.message("$root"), .threadReply("$t1", root: try EventId("$root"))], edges: try UnreadEdges.first())
        try await fixture.receipt(Self.room, from: UnreadFixture.me, at: try EventId("$root"))
        try await fixture.write { txn throws(StoreFailure) in
            try txn.execute(OldRuleRows.totalCountsTheThread, NoBindings(), effect: .bookkeeping)
            try txn.execute(OldRuleRows.noFollowedThreadsRow, NoBindings(), effect: .bookkeeping)
        }
        let stuck = try await fixture.counts(Self.room)

        // Act
        let named = try await fixture.drainRuleRevision()
        let recounted = try await fixture.drainRecount()
        let after = try await fixture.counts(Self.room)

        // Assert
        guard case .counted(let before) = stuck, case .counted(let now) = after else {
            Issue.record("the room has no counts: \(stuck), \(after)")
            return
        }
        #expect(before.total.unread == .exact(1))
        #expect(named == 1 && recounted == 1)
        #expect(now.total.unread == .exact(0))
        #expect(try await fixture.auditMatches(Self.room))
    }

    /// Once the stamp is written, a second launch's drain names no room and recounts nothing.
    @Test func aSecondLaunchRecountsNothing() async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)
        try await fixture.sync(Self.room, [.message("$m1")], edges: try UnreadEdges.first())
        _ = try await fixture.drainRuleRevision()
        _ = try await fixture.drainRecount()

        // Act
        let named = try await fixture.drainRuleRevision()
        let recounted = try await fixture.drainRecount()

        // Assert
        #expect(named == 0)
        #expect(recounted == 0)
    }
}

extension UnreadFixture {
    /// Drains the rule-revision job chunk by chunk, as the first drain after a launch does; returns the rooms it named
    /// for the recount.
    func drainRuleRevision() async throws -> Int {
        let job = UnreadRuleRevisionJob()
        var named = 0
        while case .chunk(let plan) = try await read({ txn throws(StoreFailure) in try job.prepareChunk(txn) }) {
            let output = try await job.compute(plan)
            let outcome = try await write { txn throws(StoreFailure) in try job.commit(output, in: &txn) }
            guard case .progressed(let count) = outcome else {
                break
            }
            named += count
        }
        return named
    }
}

/// The rows an older build left: a total that counts a thread's replies, and no followed threads' row.
enum OldRuleRows: StoreStatement {
    /// The total counts the thread's reply.
    case totalCountsTheThread
    /// No followed threads' row.
    case noFollowedThreadsRow

    /// None.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .totalCountsTheThread: "UPDATE room_unread SET unread = 1, notify = 1 WHERE thread = 1"
        case .noFollowedThreadsRow: "DELETE FROM room_unread WHERE thread = 4"
        }
    }
    /// `sync`.
    var module: SchemaModuleID { SyncModule.id }
}

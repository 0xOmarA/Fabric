import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// A store counted under an older rule (every thread's replies in the room's total, or every followed thread's) is
/// recounted under today's rule (only a thread's mentions) once, at the first drain of a build that has it, without waiting for anything to
/// happen in its rooms; a later drain recounts nothing.
@Suite(.scratchDirectory)
struct UnreadRuleRevisionTests {
    /// The room every test uses.
    static let room = try! RoomId("!rule:example.org")

    /// A room held unread only by Alice's reply in her own thread, as an older build stored it (its total counts the
    /// reply, and it has no followed threads' row): the first drain names it and recounts it, which leaves its total at
    /// the main timeline's count with no new event.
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
        let processed = try await fixture.drainRuleRevision()
        let after = try await fixture.counts(Self.room)

        // Assert
        guard case .counted(let before) = stuck, case .counted(let now) = after else {
            Issue.record("the room has no counts: \(stuck), \(after)")
            return
        }
        #expect(before.total.unread == .exact(1))
        #expect(processed == 2, "one room named, one recounted")
        #expect(now.total.unread == .exact(0))
        #expect(try await fixture.auditMatches(Self.room))
    }

    /// A thread the user was mentioned in is theirs once a store written before it is recounted: Alice mentioned the user
    /// in her thread and the user read it, as an older build stored it (the thread not followed); after the first drain
    /// Alice's next plain reply in it counts in the thread, not in the room's total (R18: only mentions do).
    @Test func aThreadTheUserWasMentionedInIsTheirsAfterTheFirstDrain() async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)
        let root = try EventId("$root")
        try await fixture.sync(Self.room, [.message("$root"), Self.mentioningReply("$t1", root: root)], edges: try UnreadEdges.first())
        try await fixture.receipt(Self.room, from: UnreadFixture.me, at: try EventId("$t1"))
        try await fixture.write { txn throws(StoreFailure) in
            try txn.execute(OldRuleRows.noThreadFollowed, NoBindings(), effect: .bookkeeping)
        }

        // Act
        _ = try await fixture.drainRuleRevision()
        try await fixture.sync(Self.room, [.threadReply("$t2", root: root)], edges: try UnreadEdges.next(since: 1, limit: 20))
        let after = try await fixture.counts(Self.room)

        // Assert
        guard case .counted(let now) = after else {
            Issue.record("the room has no counts: \(after)")
            return
        }
        #expect(now.total.unread == .exact(0))
        #expect(now.threads.values.map(\.unread) == [.exact(1)], "\(now.threads)")
    }

    /// Once the stamp is written, a second launch's drain names no room and recounts nothing.
    @Test func aSecondLaunchRecountsNothing() async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)
        try await fixture.sync(Self.room, [.message("$m1")], edges: try UnreadEdges.first())
        _ = try await fixture.drainRuleRevision()

        // Act
        let processed = try await fixture.drainRuleRevision()

        // Assert
        #expect(processed == 0)
    }
}

extension UnreadRuleRevisionTests {
    /// Alice's reply in the thread of `root` that mentions the user (`m.mentions`).
    static func mentioningReply(_ id: String, root: EventId) -> UnreadEvent {
        UnreadEvent(
            id: try! EventId(id), sender: UnreadFixture.alice, type: "m.room.message", stateKey: nil,
            content: #"{"msgtype":"m.text","body":"look here","m.mentions":{"user_ids":["@me:example.org"]},"m.relates_to":{"rel_type":"m.thread","event_id":"\#(root.rawValue)"}}"#)
    }
}

extension UnreadFixture {
    /// Drains the rule-revision job chunk by chunk, as the first drain after a launch does; returns the rooms it named
    /// and the rooms it recounted.
    func drainRuleRevision() async throws -> Int {
        let job = UnreadRuleRevisionJob(counts: counts, relations: RelationsIndex(ownUser: Self.me, plaintext: plaintexts))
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
    /// No thread the user follows (an older build did not follow a thread for a mention).
    case noThreadFollowed

    /// None.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .totalCountsTheThread: "UPDATE room_unread SET unread = 1, notify = 1 WHERE thread = 1"
        case .noFollowedThreadsRow: "DELETE FROM room_unread WHERE thread = 4"
        case .noThreadFollowed: "UPDATE thread_summary SET participated = 1"
        }
    }
    /// `sync`.
    var module: SchemaModuleID { SyncModule.id }
}

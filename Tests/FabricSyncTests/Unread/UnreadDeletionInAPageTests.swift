import FabricCore
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// A deletion that arrives in a page of older messages leaves the counts as a full recount gives them (DC 11.4; the
/// owner's report of counts that reading does not clear). The writes are the wide unread histories' seeds 242 and 277
/// as `WideReplay.shrink` left them, edges and contents included: both ended with a room counted again from scratch that
/// kept a followed-threads row counting nothing (fixed in `UnreadCounts.rebuildRoom`).
@Suite(.scratchDirectory)
struct UnreadDeletionInAPageTests {
    /// The room, as the wide histories name it.
    static let room = try! RoomId("!wide:example.org")

    /// A message event from `sender` with `content`.
    static func event(_ id: String, _ sender: UserId, type: String = "m.room.message", _ content: String) -> UnreadEvent {
        UnreadEvent(id: try! EventId(id), sender: sender, type: type, stateKey: nil, content: content)
    }

    /// The rows of `fixture`'s room, stored and rebuilt, for a report.
    static func rows(_ fixture: UnreadFixture) async throws -> String {
        let counts = fixture.counts
        let rows = try await fixture.read { txn throws(StoreFailure) in try counts.auditRows(.room(Self.room), from: txn) }
        return "stored \(rows.stored) rebuilt \(rows.rebuilt)"
    }

    /// Seed 242: the account replies in the thread of a root the Mac does not hold; a limited batch leaves a gap; Alice
    /// replies in the thread; a page fills the gap with the account's deletion of its own reply. The counts equal a
    /// recount.
    @Test func ownReplyDeletedInAPage() async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)
        var audits: [Bool] = []
        let me = UnreadFixture.me
        let alice = UnreadFixture.alice
        try await fixture.settledSync(
            Self.room, [Self.event("$w1", me, #"{"msgtype":"m.text","body":"my reply","m.relates_to":{"rel_type":"m.thread","event_id":"$w0"}}"#)],
            edges: try UnreadEdges.first())
        audits.append(try await fixture.auditMatches(Self.room))
        try await fixture.settledSync(
            Self.room, [Self.event("$w6", alice, #"{"msgtype":"m.text","body":"hello"}"#)],
            edges: try UnreadEdges.next(since: 4, limit: 1, limited: .limited, prevBatch: 6))
        audits.append(try await fixture.auditMatches(Self.room))
        try await fixture.settledSync(
            Self.room, [Self.event("$w8", alice, #"{"msgtype":"m.text","body":"in thread","m.relates_to":{"rel_type":"m.thread","event_id":"$w0"}}"#)],
            edges: try UnreadEdges.next(since: 7, limit: 20))
        audits.append(try await fixture.auditMatches(Self.room))

        // Act
        try await fixture.settledPage(Self.room, with: [Self.event("$w4", me, type: "m.room.redaction", #"{"redacts":"$w1"}"#)])
        let audited = try await fixture.auditMatches(Self.room)
        let report = try await Self.rows(fixture)

        // Assert
        #expect(audits.allSatisfy { $0 }, "audits after each write: \(audits)")
        #expect(audited, "\(report)")
    }

    /// Seed 277: Alice's mention and her reply in its thread; the account rejoins; a limited batch leaves a gap; the
    /// account's receipt names `$w16`, in the gap; a page brings `$w16` and Alice's deletion of it. The counts equal a
    /// recount.
    @Test func aPageBringingAMessageAndItsDeletion() async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)
        var audits: [Bool] = []
        let alice = UnreadFixture.alice
        let mention = #"{"msgtype":"m.text","body":"look here","m.mentions":{"user_ids":["@me:example.org"]}}"#
        try await fixture.settledSync(Self.room, [Self.event("$w6", alice, mention)], edges: try UnreadEdges.next(since: 5, limit: 20))
        audits.append(try await fixture.auditMatches(Self.room))
        try await fixture.settledSync(
            Self.room, [Self.event("$w11", alice, #"{"msgtype":"m.text","body":"in thread","m.relates_to":{"rel_type":"m.thread","event_id":"$w6"}}"#)],
            edges: try UnreadEdges.next(since: 9, limit: 20))
        audits.append(try await fixture.auditMatches(Self.room))
        try await fixture.applyOwnMembership(.joined, room: Self.room)
        audits.append(try await fixture.auditMatches(Self.room))
        try await fixture.settledSync(
            Self.room, [Self.event("$w18", alice, mention)], edges: try UnreadEdges.next(since: 16, limit: 1, limited: .limited, prevBatch: 18))
        audits.append(try await fixture.auditMatches(Self.room))
        try await fixture.receipt(Self.room, from: UnreadFixture.me, at: try EventId("$w16"))
        audits.append(try await fixture.auditMatches(Self.room))

        // Act
        try await fixture.settledPage(
            Self.room,
            with: [
                Self.event("$w16", alice, #"{"msgtype":"m.text","body":"hello"}"#), Self.event("$w17", alice, type: "m.room.redaction", #"{"redacts":"$w16"}"#),
            ])
        let audited = try await fixture.auditMatches(Self.room)
        let report = try await Self.rows(fixture)

        // Assert
        #expect(audits.allSatisfy { $0 }, "audits after each write: \(audits)")
        #expect(audited, "\(report)")
    }
}

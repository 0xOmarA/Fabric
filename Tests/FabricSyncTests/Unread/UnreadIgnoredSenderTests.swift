import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Testing

/// Ignoring someone takes their messages out of the counts at once (DC 9.9, 11.2; the owner's report of counts that
/// reading does not clear): their unread messages and their mentions stop counting in the commit that ignores them,
/// as a full recount says.
@Suite(.scratchDirectory)
struct UnreadIgnoredSenderTests {
    /// The room.
    static let room = try! RoomId("!ignored-counts:example.org")

    /// Stores the account's `m.ignored_user_list` naming `users`, through the sync pipeline's write of global
    /// account data.
    static func ignore(_ users: [UserId], in fixture: UnreadFixture) async throws {
        let listed = users.map { #""\#($0.rawValue)":{}"# }.joined(separator: ",")
        let event = Decoded<AccountDataEvent>.decode(
            from: try JSONDocument.parse(Array(#"{"type":"m.ignored_user_list","content":{"ignored_users":{\#(listed)}}}"#.utf8)).root)
        try await fixture.write { txn throws(StoreFailure) in
            try GlobalAccountData.write([event], creator: IntentCreator(kinds: IntentKindRegistry()), trace: TraceID.random(), in: &txn)
        }
    }

    /// Alice's message and her mention of the account are unread; ignoring her leaves nothing unread and nothing
    /// mentioning the account, in the conversation and in her thread.
    @Test func ignoringSomeoneTakesTheirMessagesOutOfTheCounts() async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)
        try await fixture.settledSync(
            Self.room, [.message("$mine", from: UnreadFixture.me), .message("$hello"), .mention("$look"), .threadReply("$reply", root: try EventId("$mine"))],
            edges: try UnreadEdges.first())
        guard case .counted(let before) = try await fixture.counts(Self.room) else {
            throw UnreadFixtureError.notCounted
        }

        // Act
        try await Self.ignore([UnreadFixture.alice], in: fixture)
        guard case .counted(let after) = try await fixture.counts(Self.room) else {
            throw UnreadFixtureError.notCounted
        }
        let counts = fixture.counts
        let rows = try await fixture.read { txn throws(StoreFailure) in try counts.auditRows(.room(Self.room), from: txn) }

        // Assert
        // Her message and her mention count in the total; her plain reply in the thread the account follows counts in
        // that thread alone (R18, Slack's rule).
        #expect(before.total.unread == .exact(2))
        #expect(before.total.highlight == .exact(1))
        #expect(before.threads.values.map(\.unread) == [.exact(1)], "\(before.threads)")
        #expect(after.total.unread == .exact(0))
        #expect(after.total.highlight == .exact(0))
        #expect(after.threads.values.allSatisfy { $0.unread.value == 0 })
        #expect(try await fixture.auditMatches(Self.room), "stored \(rows.stored) rebuilt \(rows.rebuilt)")
    }
}

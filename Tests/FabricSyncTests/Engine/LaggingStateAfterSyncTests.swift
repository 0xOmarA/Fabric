import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// The stream over the answer tuwunel gave member B before a guest's message went undecryptable
/// (`GuestVerificationSystemTests`, DC 6.10): the guest's join in the room's timeline, and a `state_after` taken from the
/// room's state before the join (tuwunel answers a long poll the join woke before it sets the room's current state), so it
/// lists no member event. Nothing later has to repeat the join, and B encrypted its next message to itself alone.
@Suite(.scratchDirectory)
struct LaggingStateAfterSyncTests {
    /// The account joined an encrypted room with Alice, with a complete member list (its block carries the create
    /// event, D24). After the answer that carries the guest's join only in its timeline, the list reads partial, so the
    /// next encrypted send fetches the members first, and the joined members are still the two the state names.
    @Test func aJoinOnlyTheTimelineCarriesLeavesTheMemberListPartial() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        let me = LocalEngine.me.rawValue
        let state =
            SyntheticSync.baseState(room: Self.room, creator: Self.alice, encrypted: true)
            + [
                SyntheticSync.state("$alice_join", type: "m.room.member", key: Self.alice, sender: Self.alice, content: #"{"membership":"join"}"#),
                SyntheticSync.ownJoin(of: Self.room, user: me),
            ]
        let joined = SyntheticSync.room(Self.room, state: state, timeline: [SyntheticSync.message("$hello", sender: me, body: "hello")])
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1")))
        local.server.answer(since: "s1", with: .body(SyntheticSync.response(nextBatch: "s2", joined: [joined])))
        try await local.apply(through: "s2")
        let beforeTheJoin = try await Self.coverage(local)
        let guestJoin = SyntheticSync.state(
            "$guest_join", type: "m.room.member", key: Self.guest, sender: Self.guest, content: #"{"membership":"join","displayname":"Ada"}"#)
        let encryption = SyntheticSync.state(
            "$encryption_lag_example.org", type: "m.room.encryption", key: "", sender: Self.alice, content: #"{"algorithm":"m.megolm.v1.aes-sha2"}"#)
        let lagging = SyntheticSync.room(Self.room, state: [encryption], timeline: [guestJoin])
        local.server.answer(since: "s2", with: .body(SyntheticSync.response(nextBatch: "s3", joined: [lagging])))

        // Act
        try await local.apply(through: "s3")
        let afterTheJoin = try await Self.coverage(local)
        let room = try RoomId(Self.room)
        let members = try await local.read { snapshot throws(StoreFailure) in try snapshot.query(LocalJoinedCount.ofRoom, room.rawValue).first ?? 0 }

        // Assert
        #expect(beforeTheJoin == "2|2")
        #expect(afterTheJoin == "1|2")
        #expect(members == 2)
    }

    /// The room.
    private static let room = "!lag:example.org"
    /// The room's creator.
    private static let alice = "@alice:example.org"
    /// The guest who joins.
    private static let guest = "@guest:example.org"

    /// The room's coverage codes, `member|state`.
    private static func coverage(_ local: LocalEngine) async throws -> String? {
        let room = try RoomId(Self.room)
        return try await local.read { snapshot throws(StoreFailure) in try snapshot.query(LocalCoverage.ofRoom, room.rawValue).first }
    }
}

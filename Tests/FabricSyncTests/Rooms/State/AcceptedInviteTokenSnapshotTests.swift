import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// DC 9.9's accepted third-party invitation tokens against a snapshot fetched outside the stream (DC 6.5 "Stream
/// wins"; CR-W6-20): a member key the stream wrote after the snapshot's request keeps the stream's event, yet the token
/// the snapshot's member event carries is still recorded, since the token says the invitation was used whichever event
/// the key keeps.
@Suite(.scratchDirectory)
struct AcceptedInviteTokenSnapshotTests {
    /// Carol, the invitee.
    static let carol = "@carol:example.org"
    /// The content of Bob's invitation of Carol.
    static let invitationContent = #"{"display_name":"c…@e…","key_validity_url":"https://id.example.org/v","public_key":"k"}"#

    /// Bob's invitation `tok-a` is in the room; after a snapshot request was issued, the stream wrote Carol's member
    /// key with a display-name change that carries no token. The snapshot then answers with Carol's join bound to
    /// `tok-a`: Carol's key keeps the stream's event, `tok-a` is recorded, and the invitation is no longer pending.
    @Test func tokenOfAMemberKeyTheStreamKeepsIsStillRecorded() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        let invitation = try RoomEvents.state("m.room.third_party_invite", "tok-a", Self.invitationContent, id: "$invite")
        try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(try RoomEvents.baseRoom() + [invitation])))
        let issued = try await harness.commit()
        let renamed = try RoomEvents.state(
            "m.room.member", Self.carol, #"{"membership":"join","displayname":"Carol"}"#, id: "$renamed", sender: Self.carol)
        try await harness.apply(try RoomEvents.join(RoomEvents.after([renamed])))
        let boundJoin = """
            {"membership":"join","third_party_invite":{"display_name":"c…@e…","signed":{"mxid":"\(Self.carol)","token":"tok-a",\
            "signatures":{}}}}
            """
        let joined = try RoomEvents.state("m.room.member", Self.carol, boundJoin, id: "$joined", sender: Self.carol)
        let snapshot = try RoomEvents.join(RoomEvents.fullSnapshot(try RoomEvents.baseRoom() + [invitation, joined]))

        // Act
        let outcome = try await harness.apply(snapshot, from: .fetchedSnapshot(issuedAt: issued))
        let rows = try await harness.stateRows(RoomEvents.room)
        let invites = try await harness.read { txn throws(StoreFailure) in try RoomThirdPartyInvites.read(of: RoomEvents.room, in: txn) }

        // Assert
        #expect(outcome.keptStreamKeys == 1)
        #expect(rows.contains("m.room.member|\(Self.carol) -> $renamed valid streamDelta"))
        #expect(invites.acceptedTokens == ["tok-a"])
        #expect(invites.pending.isEmpty)
    }
}

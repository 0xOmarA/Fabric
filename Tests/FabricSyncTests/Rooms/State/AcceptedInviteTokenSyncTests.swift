import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// DC 9.9's accepted third-party invitation tokens through the sync engine (spec `third_party_invites.md`: a member
/// event bound to an invitation carries its token as `third_party_invite.signed.token`): the store records every token
/// a member event of a sync response carries in its content or its `unsigned.prev_content`, from the state block and
/// from the timeline, keeps them across later responses, and an invitation is pending only while its token is not
/// among them. Responses are scripted (an identity server, which a third-party invitation needs, is not part of the
/// test servers).
@Suite(.scratchDirectory)
struct AcceptedInviteTokenSyncTests {
    /// The room.
    static let room = "!tpi:example.org"
    /// Bob, who invites.
    static let bob = "@bob:example.org"
    /// Carol, the invitee who joins.
    static let carol = "@carol:example.org"

    /// An initial sync whose state holds Carol's member event after a display-name change, whose `prev_content` is the
    /// join that carried `tok-a`: the invitation `tok-a` is not pending, while `tok-b`, which nobody used, is.
    @Test func joinSeenOnlyInPrevContentOfAnInitialSyncBindsTheInvitation() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        let state = Self.baseState + [
            Self.invitation("tok-a", name: "c…@e…"), Self.invitation("tok-b", name: "d…@e…"),
            Self.member(Self.carol, content: #"{"membership":"join","displayname":"Carol"}"#, previous: Self.boundJoin("tok-a")),
        ]
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1", joined: [SyntheticSync.room(Self.room, state: state, timeline: [])])))
        local.server.answer(since: "s1", with: .body(SyntheticSync.response(nextBatch: "s1")))

        // Act
        try await Self.sync(local, until: "s1")
        let invites = try await Self.invites(local)

        // Assert
        #expect(invites.acceptedTokens == ["tok-a"])
        #expect(invites.pending.map(\.token) == ["tok-b"])
        #expect(invites.pending.first?.content == .invitation(displayName: "d…@e…"))
    }

    /// The invitation `tok-c` is pending after the first response (the server then has nothing new); the next response,
    /// scripted only once the first was read, carries in its timeline Carol's leave, whose `prev_content` is the join with
    /// `tok-c`, and nothing else: the invitation is no longer pending.
    @Test func leaveInTheTimelineAfterTheInvitationEndsIt() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        let state = Self.baseState + [Self.invitation("tok-c", name: "c…@e…")]
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1", joined: [SyntheticSync.room(Self.room, state: state, timeline: [])])))
        local.server.answer(since: "s1", with: .body(SyntheticSync.response(nextBatch: "s1")))
        try await Self.sync(local, until: "s1")
        let before = try await Self.invites(local)
        let leave = Self.member(Self.carol, content: #"{"membership":"leave"}"#, previous: Self.boundJoin("tok-c"), id: "$carol-left")
        local.server.answer(since: "s1", with: .body(SyntheticSync.response(nextBatch: "s2", joined: [SyntheticSync.room(Self.room, state: [], timeline: [leave])])))
        local.server.answer(since: "s2", with: .body(SyntheticSync.response(nextBatch: "s2")))

        // Act
        try await Self.sync(local, until: "s2")
        let after = try await Self.invites(local)

        // Assert
        #expect(before.pending.map(\.token) == ["tok-c"])
        #expect(after.acceptedTokens == ["tok-c"])
        #expect(after.pending.isEmpty)
    }

    /// After the join that bound `tok-a`, a limited response whose state no longer carries Carol's member event changes
    /// nothing: a reader opened afterwards on the same store still finds `tok-a`, and the invitation stays bound.
    @Test func aLimitedSyncAndAFreshReaderKeepTheTokens() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        let state = Self.baseState + [Self.invitation("tok-a", name: "c…@e…"), Self.member(Self.carol, content: Self.boundJoin("tok-a"), previous: nil)]
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1", joined: [SyntheticSync.room(Self.room, state: state, timeline: [])])))
        let message = SyntheticSync.message("$later", sender: Self.bob, body: "later")
        local.server.answer(
            since: "s1", with: .body(SyntheticSync.response(nextBatch: "s2", joined: [SyntheticSync.room(Self.room, state: [], timeline: [message], limited: true)])))
        local.server.answer(since: "s2", with: .body(SyntheticSync.response(nextBatch: "s2")))
        try await Self.sync(local, until: "s1")

        // Act
        try await Self.sync(local, until: "s2")
        let fresh = try local.fixture.readers()
        let invites = try await fresh.read { snapshot throws(StoreFailure) in try RoomThirdPartyInvites.read(of: try! RoomId(Self.room), in: snapshot) }.value

        // Assert
        #expect(invites.acceptedTokens == ["tok-a"])
        #expect(invites.pending.isEmpty)
    }

    /// Bob revokes the invitation `tok-d` by emptying its content: it is read as revoked and is not pending, while no
    /// member event ever carried its token.
    @Test func revokedInvitationWithEmptyContentIsNotPending() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        let revoked = SyntheticSync.state("$revoked", type: "m.room.third_party_invite", key: "tok-d", sender: Self.bob, content: "{}")
        local.server.answer(
            since: nil, with: .body(SyntheticSync.response(nextBatch: "s1", joined: [SyntheticSync.room(Self.room, state: Self.baseState + [revoked], timeline: [])])))
        local.server.answer(since: "s1", with: .body(SyntheticSync.response(nextBatch: "s1")))

        // Act
        try await Self.sync(local, until: "s1")
        let invites = try await Self.invites(local)

        // Assert
        #expect(invites.invitations.map(\.content) == [.revoked])
        #expect(invites.acceptedTokens.isEmpty)
        #expect(invites.pending.isEmpty)
    }

    /// The room's state before the invitations: created by Bob, with the user's and Bob's joins.
    static var baseState: [String] {
        SyntheticSync.baseState(room: room, creator: bob, encrypted: false) + [
            SyntheticSync.ownJoin(of: room, user: LocalEngine.me.rawValue),
            SyntheticSync.state("$bob-join", type: "m.room.member", key: bob, sender: bob, content: #"{"membership":"join"}"#),
        ]
    }

    /// Bob's third-party invitation with token `token` of the person named `name`.
    static func invitation(_ token: String, name: String) -> String {
        SyntheticSync.state(
            "$invite-\(token)", type: "m.room.third_party_invite", key: token, sender: bob,
            content: #"{"display_name":"\#(name)","key_validity_url":"https://id.example.org/v","public_key":"k"}"#)
    }

    /// A join content bound to the invitation of `token`.
    static func boundJoin(_ token: String) -> String {
        #"{"membership":"join","third_party_invite":{"display_name":"c…@e…","signed":{"mxid":"\#(carol)","token":"\#(token)","signatures":{}}}}"#
    }

    /// `user`'s member event with `content`, and `previous` as its `unsigned.prev_content` when given.
    static func member(_ user: String, content: String, previous: String?, id: String = "$carol") -> String {
        let unsigned = previous.map { #","unsigned":{"prev_content":\#($0)}"# } ?? ""
        return #"{"event_id":"\#(id)","type":"m.room.member","state_key":"\#(user)","sender":"\#(user)","origin_server_ts":1500,"content":\#(content)\#(unsigned)}"#
    }

    /// Runs the engine until the stored token is `token`.
    static func sync(_ local: LocalEngine, until token: String) async throws {
        try await local.sync { snapshot throws(StoreFailure) in
            guard case .stored(let record) = try snapshot.streamPosition(), case .streaming(let stored) = record.phase else {
                return false
            }
            return stored.rawValue == token
        }
    }

    /// The room's invitations and tokens.
    static func invites(_ local: LocalEngine) async throws -> RoomThirdPartyInvites {
        try await local.read { snapshot throws(StoreFailure) in try RoomThirdPartyInvites.read(of: try! RoomId(Self.room), in: snapshot) }
    }
}

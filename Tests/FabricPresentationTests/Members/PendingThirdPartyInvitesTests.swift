import FabricCore
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// The member list's pending third-party invitations (R076; DESIGN 3.13's Invited group; spec `third_party_invites.md`):
/// each `m.room.third_party_invite` of the room's state with a `display_name`, listed by that name with its inviter and
/// token, until a member event carries its token (DC 9.9's accepted tokens) or the inviter empties it.
@MainActor
@Suite(.scratchDirectory)
struct PendingThirdPartyInvitesTests {
    /// The room.
    nonisolated static let room = try! RoomId("!tpi:example.org")

    /// Alice invited "c…@e…" by email: the list's pending invitations hold it by that name, with Alice as the inviter and
    /// the invitation's token.
    @Test func pendingThirdPartyInviteIsListedByDisplayName() async throws {
        // Arrange
        let store = try await Self.room(with: [Self.invitation("tok-1", name: "c…@e…")])

        // Act
        let pending = try await Self.pending(in: store)

        // Assert
        #expect(pending == [PendingThirdPartyInvite(token: "tok-1", displayName: UserText("c…@e…"), inviter: PresentationStore.alice)])
        await store.release()
    }

    /// Carol's join carries the invitation's token `tok-1`: the invitation is consumed and no longer listed, while the
    /// unrelated `tok-2` still is.
    @Test func consumedThirdPartyInviteIsNotListed() async throws {
        // Arrange
        let store = try await Self.room(with: [
            Self.invitation("tok-1", name: "c…@e…"), Self.invitation("tok-2", name: "d…@e…"),
            #"{"event_id":"$carol","type":"m.room.member","state_key":"@carol:example.org","sender":"@carol:example.org","origin_server_ts":1700000000001,"content":{"membership":"join","third_party_invite":{"display_name":"c…@e…","signed":{"mxid":"@carol:example.org","token":"tok-1","signatures":{}}}}}"#,
        ])

        // Act
        let pending = try await Self.pending(in: store)

        // Assert
        #expect(pending.map(\.token) == ["tok-2"])
        await store.release()
    }

    /// Alice revoked the invitation by sending it again with empty content: it is not listed.
    @Test func revokedThirdPartyInviteWithEmptyContentIsNotListed() async throws {
        // Arrange
        let store = try await Self.room(with: [
            #"{"event_id":"$revoked","type":"m.room.third_party_invite","state_key":"tok-1","sender":"@alice:example.org","origin_server_ts":1700000000001,"content":{}}"#
        ])

        // Act
        let pending = try await Self.pending(in: store)

        // Assert
        #expect(pending.isEmpty)
        await store.release()
    }

    /// Alice's invitation of `token` naming `name`.
    static func invitation(_ token: String, name: String) -> String {
        #"{"event_id":"$invite-\#(token)","type":"m.room.third_party_invite","state_key":"\#(token)","sender":"@alice:example.org","origin_server_ts":1700000000000,"content":{"display_name":"\#(name)","key_validity_url":"https://id.example.org/v","public_key":"k"}}"#
    }

    /// A store where the user and Alice joined the room, whose state then gains `events` (JSON texts) as a sync's state
    /// delta delivers them.
    static func room(with events: [String]) async throws -> PresentationStore {
        let store = try await PresentationStore.make()
        try await store.join(room, name: "Invites", members: [PresentationStore.alice])
        let decoded = try events.map { try PresentationStore.event($0, in: room) }
        let delta = RoomDelta(
            room: room, section: .join, state: .after(StateBlock(events: decoded), scope: .delta),
            timeline: TimelineBatch(events: [], limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20)), receipts: [],
            accountData: [], hints: .none)
        let ingest = RoomStateIngest(account: PresentationStore.me)
        try await store.write { txn throws(StoreFailure) in
            _ = try txn.isolated(.room(room)) { txn throws(StoreFailure) in try ingest.apply(delta, from: .stream(.incremental(.unobserved)), in: &txn) }
        }
        return store
    }

    /// The pending invitations the room's member list shows after its first read.
    static func pending(in store: PresentationStore) async throws -> [PendingThirdPartyInvite] {
        let frames = TestFrames()
        let list = MemberListModel(room: room, own: nil, reader: store.readers, feed: store.feed, scheduler: frames, loading: RecordingMemberLoading())
        await frames.run { list.statistics.applications == 1 }
        guard case .loaded(let output) = list.content else {
            Issue.record("the list did not load: \(list.content)")
            return []
        }
        return output.pendingInvites.entries
    }
}

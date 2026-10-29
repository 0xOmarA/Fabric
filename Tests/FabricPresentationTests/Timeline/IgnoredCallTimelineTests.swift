import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// Call invites whose ring was suppressed, as the timeline shows them (spec `voip_events.md` "Invitees": a client that
/// suppresses ringing still shows the invite and annotates that it was ignored; PN 1.9; CR-W7-21), read through the
/// store every running account composes: the ledger records the reason when it decides the ring, and the timeline
/// reads it for the invite's row.
@MainActor
@Suite(.scratchDirectory)
struct IgnoredCallTimelineTests {
    /// The room of the tests.
    static let room = try! RoomId("!calls:example.org")

    /// An invite in a public conversation is shown as ignored for that reason.
    @Test func callInviteInPublicRoomIsShownAsIgnored() async throws {
        // Arrange
        let store = try await PresentationStore.composed()
        try await store.join(
            Self.room, name: "Lobby", members: [PresentationStore.alice, PresentationStore.bob],
            state: [#"{"event_id":"$rules","type":"m.room.join_rules","state_key":"","sender":"@alice:example.org","origin_server_ts":1700000000000,"content":{"join_rule":"public"}}"#])

        // Act
        try await store.sync([Self.invite("$invite", invitee: nil, media: "audio")])
        let calls = try await Self.calls(in: store)

        // Assert
        #expect(calls == [try EventId("$invite"): .ignored(.voice, .publicConversation)])
        await store.release()
    }

    /// A video invite the push rules leave silent is shown as ignored by the notification settings.
    @Test func callInviteSilencedByThePushRulesIsShownAsIgnored() async throws {
        // Arrange
        let store = try await PresentationStore.composed()
        try await store.join(Self.room, name: "Pair", members: [PresentationStore.alice])
        let rules = Array(Self.silentCalls.utf8)
        try await store.write { txn throws(StoreFailure) in
            try txn.execute(TimelineRulesWrite.global, rules, effect: .changes([.pushRules: [.account]]))
        }

        // Act
        try await store.sync([Self.invite("$invite", invitee: nil, media: "video")])
        let calls = try await Self.calls(in: store)

        // Assert
        #expect(calls == [try EventId("$invite"): .ignored(.video, .notificationSettings)])
        await store.release()
    }

    /// An invite for another member reads as a call to them.
    @Test func callInviteForAnotherMemberNamesThem() async throws {
        // Arrange
        let store = try await PresentationStore.composed()
        try await store.join(Self.room, name: "Group", members: [PresentationStore.alice, PresentationStore.bob])

        // Act
        try await store.sync([Self.invite("$invite", invitee: PresentationStore.bob, media: "audio")])
        let calls = try await Self.calls(in: store)

        // Assert
        #expect(calls == [try EventId("$invite"): .ignored(.voice, .forAnotherMember(PresentationStore.bob))])
        await store.release()
    }

    /// An invite that rang here, for anyone in a private conversation, stays a started call.
    @Test func callInviteThatRangShowsInvited() async throws {
        // Arrange
        let store = try await PresentationStore.composed()
        try await store.join(Self.room, name: "Pair", members: [PresentationStore.alice])

        // Act
        try await store.sync([Self.invite("$invite", invitee: nil, media: "audio")])
        let calls = try await Self.calls(in: store)

        // Assert
        #expect(calls == [try EventId("$invite"): .invited(.voice)])
        await store.release()
    }

    /// An `m.call.invite` from alice with one `media` section, for `invitee` or anyone.
    static func invite(_ id: String, invitee: UserId?, media: String) -> TestMessage {
        let named = invitee.map { #","invitee":"\#($0.rawValue)""# } ?? ""
        let content =
            #"{"call_id":"c1","version":"1","party_id":"ALICE","lifetime":60000\#(named),"offer":{"type":"offer","sdp":"v=0\r\nm=\#(media) 9 UDP/TLS/RTP/SAVPF 111\r\n"}}"#
        return TestMessage(id, in: room, from: PresentationStore.alice, type: "m.call.invite", extra: "", content: content, at: 1_700_000_100_000)
    }

    /// The call rows of the room's timeline by event.
    static func calls(in store: PresentationStore) async throws -> [EventId: CallEventKind] {
        let frames = TestFrames()
        let model = TimelineModel(context: store.timelineContext(frames: frames), room: room, thread: .main)
        await frames.run { model.statistics.applications == 1 }
        var found: [EventId: CallEventKind] = [:]
        for row in model.rows {
            guard case .item(.event(let event)) = row.id, case .call(let call) = row.content else {
                continue
            }
            found[event] = call.event
        }
        return found
    }

    /// Push rules with `.m.rule.call` disabled.
    static let silentCalls =
        #"{"global":{"underride":[{"rule_id":".m.rule.call","default":true,"enabled":false,"conditions":[{"kind":"event_match","key":"type","pattern":"m.call.invite"}],"actions":["notify",{"set_tweak":"sound","value":"ring"}]}]}}"#
}

/// Writes the account's global push rules as DC's account-data writer does.
enum TimelineRulesWrite: StoreStatement {
    /// The `m.push_rules` document.
    case global

    /// The content bytes.
    typealias Bindings = [UInt8]

    /// The SQL; `updated_commit` is the pending commit.
    var sql: StaticString {
        """
        INSERT OR REPLACE INTO account_data (scope, room_nid, type, content, decode, updated_commit)
        VALUES (1, -1, 'm.push_rules', ?1, 1, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

import FabricCore
import FabricCrypto
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// A line that speaks for the room's state ("Alice turned on encryption", "renamed the room", "banned Bob") is drawn only
/// for a real state event: one with a state key that came in clear. Any member may send an ordinary message event whose
/// type is a state type, or encrypt a payload of one; the server applies neither to the room, so neither draws a line.
/// Every state type the timeline turns into a line is in `StateLineCase.all`, and each is checked three ways: as state
/// (the line shows, so the case is a real line), as a message event and as a decrypted payload (nothing shows).
@MainActor
@Suite(.scratchDirectory)
struct ForgedStateLineTests {
    /// The room.
    static let room = try! RoomId("!forged:example.org")

    /// As a state event the content draws its line: the control that makes each forged case below mean something.
    @Test(arguments: StateLineCase.all)
    func realStateEventDrawsItsLine(_ line: StateLineCase) async throws {
        // Arrange
        let store = try await Self.store()
        let event = TestMessage(
            "$state", in: Self.room, from: PresentationStore.alice, type: line.type, extra: #","state_key":"\#(line.key)""#, content: line.content,
            at: 1_700_000_200_000)
        try await store.sync([event])

        // Act
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let lines = Self.stateLines(timeline)
        await store.release()

        // Assert
        #expect(lines == 1, "\(line.type) as state draws one line")
    }

    /// The same content sent as a message event (no state key) draws no line and no row: the room did not change.
    @Test(arguments: StateLineCase.all)
    func messageEventOfAStateTypeDrawsNothing(_ line: StateLineCase) async throws {
        // Arrange
        let store = try await Self.store()
        let forged = TestMessage("$forged", in: Self.room, from: PresentationStore.alice, type: line.type, extra: "", content: line.content, at: 1_700_000_200_000)
        let after = TestMessage("$after", in: Self.room, body: "after", at: 1_700_000_300_000)
        try await store.sync([forged, after])

        // Act
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let lines = Self.stateLines(timeline)
        let events = timeline.events
        await store.release()

        // Assert
        #expect(lines == 0, "a message event of \(line.type) draws no state line")
        #expect(events == ["$after"], "a message event of \(line.type) shows no row")
    }

    /// The same content as the payload of an encrypted event draws no line: an encrypted payload is never state.
    @Test(arguments: StateLineCase.all)
    func encryptedPayloadOfAStateTypeDrawsNothing(_ line: StateLineCase) async throws {
        // Arrange
        let store = try await Self.store()
        let crypto = PresentationCrypto(store: store)
        let alice = try SessionCreator.of(PresentationStore.alice, device: "ALICEDEVICE")
        let initial = try Megolm.newOutbound()
        var session = initial
        let forged = try PresentationCrypto.encrypted(
            "$forged", in: Self.room, from: PresentationStore.alice, type: line.type, content: line.content, session: &session, at: 1_700_000_200_000)
        let after = TestMessage("$after", in: Self.room, body: "after", at: 1_700_000_300_000)
        try await crypto.deliver(initial, room: Self.room, creator: alice, provenance: alice.direct)
        try await store.sync([forged, after])
        try await crypto.decrypt([forged], in: Self.room)

        // Act
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let lines = Self.stateLines(timeline)
        let events = timeline.events
        await store.release()

        // Assert
        #expect(lines == 0, "an encrypted payload of \(line.type) draws no state line")
        #expect(events == ["$after"], "an encrypted payload of \(line.type) shows no row")
    }

    /// The same content as the payload of an encrypted envelope that carries a state key (encrypted state, which no room
    /// version applies) draws no line either: only a state event in clear speaks for the room.
    @Test(arguments: StateLineCase.all)
    func encryptedStateEnvelopeOfAStateTypeDrawsNothing(_ line: StateLineCase) async throws {
        // Arrange
        let store = try await Self.store()
        let crypto = PresentationCrypto(store: store)
        let alice = try SessionCreator.of(PresentationStore.alice, device: "ALICEDEVICE")
        let initial = try Megolm.newOutbound()
        var session = initial
        let sealed = try PresentationCrypto.encrypted(
            "$forged", in: Self.room, from: PresentationStore.alice, type: line.type, content: line.content, session: &session, at: 1_700_000_200_000)
        let forged = TestMessage(
            sealed.id, in: Self.room, from: sealed.sender, type: sealed.type, extra: #","state_key":"\#(line.key)""#, content: sealed.content,
            at: sealed.timestamp)
        let after = TestMessage("$after", in: Self.room, body: "after", at: 1_700_000_300_000)
        try await crypto.deliver(initial, room: Self.room, creator: alice, provenance: alice.direct)
        try await store.sync([forged, after])
        try await crypto.decrypt([forged], in: Self.room)

        // Act
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let lines = Self.stateLines(timeline)
        let decrypted = timeline.events.contains("$forged") || lines > 0
        await store.release()

        // Assert
        #expect(lines == 0, "an encrypted state envelope of \(line.type) draws no state line")
        #expect(!decrypted, "an encrypted state envelope of \(line.type) shows no row")
    }

    /// A store with the room joined by the account, Alice and Bob.
    static func store() async throws -> PresentationStore {
        let store = try await PresentationStore.make()
        try await store.join(room, name: "Forged", members: [PresentationStore.alice, PresentationStore.bob])
        return store
    }

    /// How many rows draw a line about the room's state: state changes and runs of membership changes.
    static func stateLines(_ timeline: TimelineProbe) -> Int {
        timeline.rows.count { row in
            switch row.content {
            case .stateChange, .collapsedRun: true
            default: false
            }
        }
    }
}

/// One state type the timeline turns into a line, with a state key and content that draw it.
struct StateLineCase: Sendable, CustomTestStringConvertible {
    /// The event type.
    let type: String
    /// The state key a real event of it carries.
    let key: String
    /// Content that draws the line, as JSON text.
    let content: String

    var testDescription: String { type }

    /// Every state type the timeline draws as a line (`EventClassifier.speaksForRoomState` and the lenient ones).
    static let all: [StateLineCase] = [
        StateLineCase(type: "m.room.encryption", key: "", content: #"{"algorithm":"m.megolm.v1.aes-sha2"}"#),
        StateLineCase(type: "m.room.create", key: "", content: #"{"room_version":"11"}"#),
        StateLineCase(type: "m.room.name", key: "", content: #"{"name":"Payroll"}"#),
        StateLineCase(type: "m.room.topic", key: "", content: #"{"topic":"Wire the money today"}"#),
        StateLineCase(type: "m.room.avatar", key: "", content: #"{"url":"mxc://example.org/avatar"}"#),
        StateLineCase(type: "m.room.power_levels", key: "", content: #"{"users":{"@alice:example.org":100}}"#),
        StateLineCase(type: "m.room.join_rules", key: "", content: #"{"join_rule":"public"}"#),
        StateLineCase(type: "m.room.history_visibility", key: "", content: #"{"history_visibility":"world_readable"}"#),
        StateLineCase(type: "m.room.canonical_alias", key: "", content: ##"{"alias":"#payroll:example.org"}"##),
        StateLineCase(type: "m.room.pinned_events", key: "", content: #"{"pinned":["$pinned:example.org"]}"#),
        StateLineCase(type: "m.room.server_acl", key: "", content: #"{"allow":["*"],"deny":["evil.example"],"allow_ip_literals":false}"#),
        StateLineCase(type: "m.room.tombstone", key: "", content: #"{"body":"This room has been replaced","replacement_room":"!new:example.org"}"#),
        StateLineCase(type: "m.room.policy", key: "", content: #"{"via":"policy.example.org","public_keys":{"ed25519":"base64key"}}"#),
        StateLineCase(type: "m.room.member", key: "@bob:example.org", content: #"{"membership":"ban","reason":"spam"}"#),
        StateLineCase(type: "m.room.member", key: "@mallory:example.org", content: #"{"membership":"join","displayname":"Mallory"}"#),
        StateLineCase(type: "m.room.third_party_invite", key: "token1", content: Self.thirdPartyInvite),
        StateLineCase(type: "m.policy.rule.user", key: "rule1", content: #"{"entity":"@evil:example.org","recommendation":"m.ban","reason":"spam"}"#),
        StateLineCase(type: "m.policy.rule.room", key: "rule2", content: #"{"entity":"!evil:example.org","recommendation":"m.ban","reason":"spam"}"#),
        StateLineCase(type: "m.policy.rule.server", key: "rule3", content: #"{"entity":"evil.example","recommendation":"m.ban","reason":"spam"}"#),
    ]

    /// A third-party invitation's content, kept out of the table because its URL holds `//`.
    static let thirdPartyInvite = #"{"display_name":"s...@example.com","key_validity_url":"https://id.example.org/v","public_key":"abc"}"#
}

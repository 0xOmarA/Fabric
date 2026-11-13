import AppKit
import FabricAppRole
import FabricCore
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import FabricVoIP
import Foundation
import Testing

/// The call keypad through the app as it ships (v1.19 `voip_events.md` "DTMF"): Alice's app composed from its
/// composition root over an engine that stands where WebRTC answers (`AnsweringCallMedia`), and Bob a nio client of the
/// same tuwunel, who calls her with an offer he writes himself. Alice answers in the ring mirror, opens Show Keypad from
/// the call window's more menu and presses keys.
///
/// Weaker oracle, named: tones travel in the call's RTP, which neither tuwunel nor nio sees, and this engine sends no
/// RTP. Whether the call can carry tones is read the way WebRTC reads it, from whether Bob's offer names a
/// `telephone-event` codec (`AnsweringCallEngine.connect(_:)`), and the tones are read where the engine is asked for
/// them. That WebRTC really reports this and really delivers the tones is `AiortcToneCallsTests`, against aiortc's own
/// RFC 4733 reader.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct CallsKeypadCapabilityTests {
    /// Bob's call, as nio places it.
    static let bobCall = "nio-tone-call"
    /// Bob's party.
    static let bobParty = "NIOTONES"
    /// Bob's offer: one audio section with Opus and telephone events.
    static let toneOffer =
        "v=0\r\no=- 9 9 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111 126\r\nc=IN IP4 0.0.0.0\r\n"
        + "a=rtpmap:111 opus/48000/2\r\na=rtpmap:126 telephone-event/8000\r\na=sendrecv\r\n"
    /// Bob's offer: one audio section with Opus alone.
    static let plainOffer =
        "v=0\r\no=- 10 10 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\n"
        + "a=rtpmap:111 opus/48000/2\r\na=sendrecv\r\n"

    /// Bob's offer accepts telephone tones: once Alice's answered call connects, the call window's more menu offers Show
    /// Keypad, and the keys she presses reach her call's engine as tones, in the order she pressed them.
    @Test func keypadFromTheMoreMenuSendsThePressedTones() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let (app, media, room) = try await Self.connectedCall(offering: Self.toneOffer, in: scenario)
            let window = try #require(try app.calls.coordinator.window(for: room)?.callViewController)
            try await app.settle("Show Keypad offered") { window.content.offersKeypad }

            // Act
            let menu = window.makeMoreMenu()
            let item = try #require(menu.items.first { $0.title == "Show Keypad" })
            await app.act { _ = item.action.map { NSApplication.shared.sendAction($0, to: item.target, from: item) } }
            let keypad = try #require(window.keypad)
            for tone in [DialTone.one, .pound, .five] {
                let key = try #require(keypad.key(for: tone))
                await app.act { key.performClick(nil) }
            }
            try await app.settle("three tones sent") { media.engine.sentTones.count == 3 }

            // Assert
            let session = try #require(media.engine.prepared.last)
            #expect(media.engine.sentTones == [.one, .pound, .five].map { SentTone(session: session, tone: $0) })
        }
    }

    /// Bob's offer names no telephone-event codec: Alice's connected call never offers Show Keypad, so she is never
    /// given keys that could send nothing.
    @Test func keypadIsNotOfferedWhenThePeerTakesNoTones() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let (app, media, room) = try await Self.connectedCall(offering: Self.plainOffer, in: scenario)
            let window = try #require(try app.calls.coordinator.window(for: room)?.callViewController)

            // Act
            let titles = window.makeMoreMenu().items.map(\.title)

            // Assert
            #expect(window.content.facts.streams.keypad == .unavailable)
            #expect(!window.content.offersKeypad)
            #expect(!titles.contains("Show Keypad"))
            #expect(media.engine.sentTones.isEmpty)
        }
    }

    /// Alice's app, its engine and the room of a call Bob placed with `offer`, answered in the ring mirror and connected,
    /// with the engine's report of whether the call carries tones taken.
    private static func connectedCall(
        offering offer: String, in scenario: CapabilityScenario
    ) async throws -> (CapabilityApp, AnsweringCallMedia, RoomId) {
        let bob = try await scenario.server.counterpart(prefix: "bob")
        let alice = try await scenario.server.registerUser(prefix: "alice")
        let room = try await bob.createRoom(named: "Bob and Alice", members: [alice])
        let media = AnsweringCallMedia()
        let app = try await scenario.launchApp(calls: media)
        _ = try await app.signIn(alice)
        try await app.open(room)
        _ = try await bob.sendCallInvite(CapabilityCallInvite(call: bobCall, party: bobParty, invitee: alice.userID, sdp: offer), to: room)
        try await app.pressInRing(.answer, of: room)
        _ = try await app.settleCall(in: room, "Alice's answer sent") { phase in
            if case .connecting = phase { true } else { false }
        }
        let session = try #require(media.engine.prepared.last)
        await app.act { media.engine.connect(session) }
        _ = try await app.settleCall(in: room, "the call connected with its tones reported") { phase in
            if case .connected(_, let state) = phase { state.keypad == (offer.contains("telephone-event") ? .available : .unavailable) } else { false }
        }
        try await app.settle("the call window shows the connected call") {
            if case .connected = (try? app.callWindowStage(of: room)) ?? nil { true } else { false }
        }
        return (app, media, room)
    }
}

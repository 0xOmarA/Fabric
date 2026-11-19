import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import FabricVoIP
import Foundation
import Testing

/// Turning encryption on protects what is sent next, from the press, through the app as it ships on tuwunel and on Synapse
/// (DC 9.4; 2026-11-16 audit, A1). Alice turns encryption on in Room Settings of a room she shares unencrypted with Bob,
/// and at once reacts to his message and sends a message, then starts a call as soon as the menu offers it (its invite
/// goes on the call's own lane; the menu leaves calls off while the room's encryption is not yet read back), while
/// her app's `/sync`s are held for a minute so the echo of the change does not reach her (the long poll in flight when
/// the hold begins is made to return first, by a message of Bob's, so the echo cannot ride on it). A short delay on the
/// send's state probe lets the encryption write reach the server first, so the probe can supply the facts the held
/// sync would normally supply. The server's history must show her message and call invite encrypted and her reaction
/// in the allowed server-readable form.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct EncryptionTurnedOnCapabilityTests {
    /// The name of the held syncs.
    static let echo = "the echo of turning encryption on"

    /// The state key the confirmation writes and the send reads as an event.
    static let encryptionState = "/state/m.room.encryption/"

    /// A reaction, a call and a message right after Turn On, the echo held a minute: the call and the message encrypted,
    /// the reaction a clear `m.reaction` (DC 9.4's first named exception; the owner's report R19). The listener's
    /// long polls are virtual: the one in flight when the hold begins ends when the time line passes its 30 s timeout,
    /// never on the wall clock (waiting for it on the wall clock cost 90 s on tuwunel and 35 s on Synapse).
    @Test(arguments: HomeserverKind.allCases) func whatIsSentRightAfterTurnOnIsNeverInClear(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob", extensions: CapabilityServer.crossSigningExtensions)
            try await bob.crossSignOwnDevice()
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await scenario.server.createRoom(as: alice, CapabilityRoomSetup(name: "Plans", members: [bob.account]))
            let anchor = try await bob.sendText("the anchor", to: room)
            let app = try await scenario.launchApp(calls: AnsweringCallMedia())
            _ = try await app.signIn(alice)
            try await app.settleKeys(of: alice, knownTo: bob)
            try await app.open(room)
            try await app.settle("Bob's message in Alice's timeline") { (try? app.shownItem(anchor)) != nil }
            let tab = try await app.openSettings()
            let held = try await app.listener.addRule(ProxyMatch(method: .get, path: "^/_matrix/client/v3/sync$", since: .present), .hold(name: Self.echo, until: .release))
            _ = try await bob.sendText("the long poll in flight returns with this", to: room)
            try await scenario.server.timeline.advance(by: .seconds(31))
            _ = try await app.listener.awaitPending(.holdsNamed(Self.echo), .atLeast(1))
            let mark = try await app.listener.logMark()
            _ = try await app.listener.addRule(
                ProxyMatch(method: .get, path: "/state/m\\.room\\.encryption/$", query: ["format": "event"]), .delay(.seconds(5), at: .request))

            // Act
            try await app.pressSettingsLink(FormsCopy.turnOnEncryption, in: tab)
            await app.act { tab.model.confirmEncryption() }
            try await app.session.actions.react(to: anchor, in: room, with: "👍")
            try await app.send("said right after turning encryption on")
            try await app.settle("the server accepting Turn On", untilAsync: {
                try await app.listener.log(since: mark).contains {
                    $0.method == "PUT" && $0.path.hasSuffix(Self.encryptionState) && $0.status == 200 && $0.progress == .finished
                }
            })
            try await scenario.server.timeline.advance(by: .seconds(60))
            try await app.choose(.startVoiceCall)
            try await app.settle("her message, reaction and call invite at the server while the echo is held", untilAsync: {
                ((try? await Self.fromAlice(in: room, alice: alice, bob: bob, scenario: scenario))?.count ?? 0) >= 3
            })
            let whileHeld = try await Self.fromAlice(in: room, alice: alice, bob: bob, scenario: scenario)
            let stateRequests = try await app.listener.finishedLog(since: mark) { $0.path.hasSuffix(Self.encryptionState) }
            let probeStatuses = stateRequests.filter { $0.method == "GET" && $0.query["format"] == "event" }.compactMap(\.status)
            let syncsHeld = try await app.listener.pending().holds.filter { $0 == Self.echo }.count
            try await app.listener.removeRule(held)
            _ = try await app.listener.release(name: Self.echo)
            try await app.settle("the room shown encrypted once the echo arrives") { tab.model.settingsShown.encrypted }
            let all = try await scenario.server.contentHistory(of: room, as: bob.account).filter { $0.sender == alice.userID && Self.isSent($0.type) }

            // Assert
            #expect(syncsHeld >= 1, "the echo was held")
            #expect(probeStatuses.contains(200), "the send read the state event")
            #expect(!probeStatuses.contains(404), "the probe did not race Turn On")
            #expect(whileHeld.count >= 3, "her sends reached the server while the echo was held")
            let sealed = whileHeld.filter { $0.type != "m.reaction" }
            #expect(sealed.allSatisfy { $0.type == "m.room.encrypted" }, "in clear while the echo was held: \(whileHeld.map(\.type))")
            #expect(all.filter { $0.type == "m.reaction" }.count == 1)
            #expect(all.filter { $0.type != "m.reaction" }.allSatisfy { $0.type == "m.room.encrypted" }, "in clear: \(all.map(\.type))")
            #expect(all.filter { $0.type != "m.reaction" }.allSatisfy { $0.content["body"] == nil && $0.content["algorithm"] == "m.megolm.v1.aes-sha2" })
        }
    }

    /// Whether Alice sending an event of `type` is something she sent, not state.
    static func isSent(_ type: String) -> Bool {
        type == "m.room.encrypted" || type == "m.room.message" || type == "m.reaction" || type.hasPrefix("m.call.")
    }

    /// The server's copy of what Alice sent into `room`, state left out.
    static func fromAlice(
        in room: RoomId, alice: TestAccount, bob: CapabilityCounterpart, scenario: CapabilityScenario
    ) async throws -> [CapabilityRoomEvent] {
        try await scenario.server.contentHistory(of: room, as: bob.account).filter { $0.sender == alice.userID && isSent($0.type) }
    }
}

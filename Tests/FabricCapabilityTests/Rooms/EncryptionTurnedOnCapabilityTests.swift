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
/// and at once reacts to his message, starts a call (its invite goes on the call's own lane) and sends a message, while
/// her app's `/sync`s are held for a minute so the echo of the change does not reach her. The server's own copy of
/// everything she sent is read back: nothing of hers is a message, a reaction or a call event in clear, before or after
/// the echo.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct EncryptionTurnedOnCapabilityTests {
    /// The name of the held syncs.
    static let echo = "the echo of turning encryption on"

    /// A reaction, a call and a message right after Turn On, the echo held a minute.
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

            // Act
            try await app.pressSettingsLink(FormsCopy.turnOnEncryption, in: tab)
            await app.act { tab.model.confirmEncryption() }
            try await app.session.actions.react(to: anchor, in: room, with: "👍")
            try await app.choose(.startVoiceCall)
            try await app.send("said right after turning encryption on")
            try await scenario.server.timeline.advance(by: .seconds(60))
            let whileHeld = try await Self.fromAlice(in: room, alice: alice, bob: bob, scenario: scenario)
            try await app.listener.removeRule(held)
            _ = try await app.listener.release(name: Self.echo)
            let server = scenario.server
            try await app.settle("her message, reaction and call invite at the server", untilAsync: {
                ((try? await Self.fromAlice(in: room, alice: alice, bob: bob, scenario: scenario))?.count ?? 0) >= 3
            })
            let all = try await server.contentHistory(of: room, as: bob.account).filter { $0.sender == alice.userID && Self.isSent($0.type) }

            // Assert
            #expect(whileHeld.allSatisfy { $0.type == "m.room.encrypted" }, "in clear while the echo was held: \(whileHeld.map(\.type))")
            #expect(all.allSatisfy { $0.type == "m.room.encrypted" }, "in clear: \(all.map(\.type))")
            #expect(all.allSatisfy { $0.content["body"] == nil && $0.content["algorithm"] == "m.megolm.v1.aes-sha2" })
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

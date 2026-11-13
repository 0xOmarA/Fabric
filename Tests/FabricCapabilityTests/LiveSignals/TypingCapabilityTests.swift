import FabricCore
import FabricPresentation
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Typing through the app as it ships (PLAN W15.2; trace row CAP-typing; DC 12.1 `sync.typing`,
/// `typing_notifications.md`; DESIGN C59): Alice's keystrokes in the room's composer announce her as typing until she
/// pauses, which tuwunel serves and nio's own sync applies; Bob's typing from nio shows in the typing line under Alice's
/// composer until he stops.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct TypingCapabilityTests {
    /// Alice types into the composer: tuwunel serves her in the room's `m.typing` and nio's sync lists her as typing.
    /// She pauses for the idle limit (`TypingPolicy.idleLimit`, the test's to advance) and the stop reaches both: the
    /// room's typers are empty again at tuwunel and at nio, and her own sync brought both lists back.
    @Test(arguments: HomeserverKind.allCases) func typingFromTheComposerReachesNioAndTuwunel(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)

            // Act
            try await app.type("Lunch")
            try await app.settle("Alice's typing back from her own sync") {
                (try? app.ephemeral().typing[room]?.contains(alice.userID)) == true
            }
            let typingAtTuwunel = try await scenario.server.served(room, as: bob.account).typing
            let typingAtNio = try await bob.signals(in: room).typing
            try await scenario.server.timeline.advance(by: TypingPolicy.idleLimit)
            try await app.settle("Alice's stop back from her own sync") {
                (try? app.ephemeral().typing[room]?.contains(alice.userID)) != true
            }
            let stoppedAtTuwunel = try await scenario.server.served(room, as: bob.account).typing
            let stoppedAtNio = try await bob.signals(in: room).typing

            // Assert
            #expect(typingAtTuwunel == [alice.userID])
            #expect(typingAtNio == [alice.userID])
            #expect(stoppedAtTuwunel.isEmpty)
            #expect(stoppedAtNio.isEmpty)
        }
    }

    /// Bob starts typing from nio: tuwunel serves him in the room's `m.typing`, and the typing line under Alice's
    /// composer names him ("Bob is typing…", by his name in the room), which VoiceOver reads as "Bob is typing". He
    /// stops, and the line goes.
    @Test(arguments: HomeserverKind.allCases) func typingFromNioShowsInTheComposerStrip(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let bobsName = try await scenario.server.displayName(of: bob.user, as: alice)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)

            // Act
            try await bob.setTyping(true, in: room)
            try await app.settle("Bob in Alice's typing line") { (try? app.typingLine()) != nil }
            let shown = try app.typingLine()
            let spoken = try app.spokenTypingLine()
            let typingAtTuwunel = try await scenario.server.served(room, as: alice).typing
            try await bob.setTyping(false, in: room)
            try await app.settle("Alice's typing line empty again") { (try? app.typingLine()) == nil }
            let stoppedAtTuwunel = try await scenario.server.served(room, as: alice).typing

            // Assert
            #expect(typingAtTuwunel == [bob.user])
            #expect(shown.map(Self.withoutIsolates) == "\(bobsName) is typing…")
            #expect(spoken.map(Self.withoutIsolates) == "\(bobsName) is typing")
            #expect(try app.typingLine() == nil)
            #expect(stoppedAtTuwunel.isEmpty)
        }
    }

    /// `text` without the bidirectional isolates the localised line wraps a name in.
    static func withoutIsolates(_ text: String) -> String {
        String(text.unicodeScalars.filter { !(0x2066...0x2069).contains($0.value) }.map(Character.init))
    }
}

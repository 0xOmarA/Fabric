import FabricCore
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Send and receive through the app as it ships (PLAN W15.2; trace rows CAP-send and CAP-receive): the app composed
/// from its composition root signs Alice in through its sign-in form against tuwunel, and Bob is a nio client of the
/// same server. Each test names its capability first, so the trace table maps it.
///
/// The pattern every capability group follows: the server and its counterparts set up the world straight at tuwunel
/// (here, Bob's room with Alice in it), the app is driven only through its window, and the effect is read where another
/// user sees it (nio's own sync, tuwunel's `/messages` as Bob) and, for the reverse, where Alice sees it (the timeline
/// the window draws). Every wait settles the app with the server's listener (`CapabilityApp.settle(_:until:)`), so a
/// capability that is not wired fails at rest instead of waiting.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SendReceiveCapabilityTests {
    /// Alice types a message into the room's composer and presses Return: tuwunel holds it as her `m.room.message` with
    /// that body, nio delivers it to Bob, and her own timeline shows it as the placed event, not an echo.
    @Test(arguments: HomeserverKind.allCases) func sendFromTheComposerReachesNioAndTuwunel(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)

            // Act
            try await app.send("Lunch at noon?")
            try await app.settle("the sent message placed in Alice's timeline") {
                (try? app.shownMessages().contains { $0.sender == alice.userID && $0.text == "Lunch at noon?" }) == true
            }

            // Assert
            let atTuwunel = try await scenario.server.history(of: room, as: bob.account).filter { $0.type == "m.room.message" }
            let atNio = try await bob.messages(in: room).filter { $0.sender == alice.userID }
            let shown = try app.shownMessages().filter { $0.sender == alice.userID }
            #expect(atTuwunel.map(\.sender) == [alice.userID])
            #expect(atTuwunel.map(\.body) == ["Lunch at noon?"])
            #expect(atNio.map(\.event) == atTuwunel.map(\.event))
            #expect(atNio.map(\.body) == ["Lunch at noon?"])
            #expect(shown.map(\.event) == atTuwunel.map(\.event))
        }
    }

    /// Bob sends from nio: the app's sync brings it, and Alice's open room shows it as Bob's message with its text,
    /// under the event tuwunel gave it.
    @Test(arguments: HomeserverKind.allCases) func receiveFromNioShowsInTheOpenTimeline(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)

            // Act
            let sent = try await bob.sendText("See you there", to: room)
            try await app.settle("Bob's message in Alice's timeline") {
                (try? app.shownMessages().contains { $0.event == sent }) == true
            }

            // Assert
            let shown = try app.shownMessages().filter { $0.sender == bob.user }
            #expect(shown == [ShownMessage(event: sent, sender: bob.user, text: "See you there")])
        }
    }
}

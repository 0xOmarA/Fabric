import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Typing while only previewing a search result, through the app as it ships against a real server (DESIGN.md 3.6.5;
/// the rule that nothing another person sees follows from looking): Alice searches, chooses Bob's message, which shows
/// its conversation beside the results, and types into its composer. The server never serves her as typing there.
/// Return makes the result her conversation, and the next keystroke reaches the server, so the silence before was the
/// preview's. The server serves the keystroke's notice before the app's clock moves, as the app's idle stop would clear
/// it first on a loaded Mac.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct PreviewTypingCapabilityTests {
    /// While previewed, Alice's keystrokes leave the room's typers empty at the server once the app is at rest; once the
    /// result is opened, her next keystroke makes the server serve her as typing.
    @Test(arguments: HomeserverKind.allCases) func typingInAPreviewedResultReachesNobody(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Harbour", members: [alice])
            let other = try await bob.createRoom(named: "Elsewhere", members: [alice])
            let found = try await bob.sendText("the ferry leaves at nine", to: room)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(other)
            try await app.searchMessages(for: "ferry")
            _ = try await app.openSearchResult(found)

            // Act
            try await app.type("Hi")
            try await app.settle("the app at rest") { true }
            let whilePreviewed = try await scenario.server.served(room, as: bob.account).typing
            let window = try app.window
            await app.act { window.search?.page.commitChosen() }
            try await app.settle("the result opened as the conversation") { window.search?.isOpen != true }
            try await app.type("!")
            try await scenario.server.untilTyping(alice.userID, in: room, as: bob.account)
            try await app.settle("Alice's typing back from her own sync") {
                (try? app.ephemeral().typing[room]?.contains(alice.userID)) == true
            }
            let afterOpening = try await scenario.server.served(room, as: bob.account).typing

            // Assert
            #expect(whilePreviewed.isEmpty)
            #expect(afterOpening == [alice.userID])
        }
    }
}

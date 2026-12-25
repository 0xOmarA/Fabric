import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Typing while only previewing a search result, through the app as it ships against a real server (DESIGN.md 3.6.5;
/// the rule that nothing another person sees follows from looking): Alice searches, chooses Bob's message, which shows
/// its conversation beside the results, and types into its composer. The server never serves her as typing there.
/// Return makes the result her conversation, and the next keystroke reaches the server, so the silence before was the
/// preview's. After the keystroke the test reads only what the server serves Bob, on the server's real long polls, and
/// never moves the app's clock: moving it reached the app's 5 s idle stop on a loaded Mac before Alice's own sync
/// brought her notice back, and the stop cleared it.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct PreviewTypingCapabilityTests {
    /// While previewed, Alice's keystrokes leave the room's typers empty at the server once the app is at rest; once the
    /// result is opened, her next keystroke makes the server serve her as typing.
    @Test(arguments: HomeserverKind.allCases) func typingInAPreviewedResultReachesNobody(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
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

            try await app.type("Hi")
            try await app.settle("the app at rest") { true }
            let whilePreviewed = try await scenario.server.served(room, as: bob.account).typing
            let window = try app.window
            await app.act { window.search?.page.commitChosen() }
            try await app.settle("the result opened as the conversation") { window.search?.isOpen != true }
            let justOpened = try await scenario.server.served(room, as: bob.account).typing
            #expect(whilePreviewed.isEmpty && justOpened.isEmpty)
            #expect(window.pane.composer?.textView.string == "Hi")
            try await app.type("!")
            try await scenario.server.untilTyping(alice.userID, in: room, as: bob.account)
            let afterOpening = try await scenario.server.served(room, as: bob.account).typing

            #expect(afterOpening == [alice.userID])
        }
    }
}

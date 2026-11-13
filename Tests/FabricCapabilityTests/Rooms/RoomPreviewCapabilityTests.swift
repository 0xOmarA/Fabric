import AppKit
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricProtocol
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The room preview through the app as it ships (DESIGN.md 3.15.3, 3.15.8): Alice signs in through the window and
/// previews a room Bob made, before joining it, from Browse Public Rooms' View and from a link; Bob is a nio client.
/// What the preview shows is compared with what Bob set up, the account's membership is read at tuwunel before and after
/// Join, and Bob's nio reads her join.
///
/// Breakage (recorded 2026-11-12): without the window's preview, the directory row offers no View and the link asks the
/// join question instead of showing the room; both tests then stop at "the preview sheet".
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RoomPreviewCapabilityTests {
    /// How long the proxy keeps each `GET /events` poll before forwarding it: far beyond what any settle moves the clock.
    static let pollPause = Duration.seconds(3600)

    /// Bob lists a world-readable room with a topic and says something in it. Alice's directory row offers View; the
    /// preview names the room, its topic and member count and shows Bob's message without her joining; a message Bob
    /// sends while the preview is open appears in it; Join then joins her at tuwunel and shows the conversation.
    @Test func directoryViewPreviewsAWorldReadableRoomThenJoinsIt() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let name = scenario.server.ownName("Atrium")
            let room = try await scenario.server.createRoom(
                as: bob.account, CapabilityRoomSetup(name: name, topic: "Open to all readers", listed: true, joinRule: .publicRoom))
            try await bob.setState("m.room.history_visibility", content: ["history_visibility": "world_readable"], in: room)
            _ = try await bob.sendText("hello before you join", to: room)
            let app = try await scenario.launchApp()
            let session = try await app.signIn(alice)
            let window = try app.window
            let page = try await app.openDirectory()
            try await app.search(name, in: page)
            /* The preview follows the room through `GET /events` long polls, which tuwunel holds for up to 30 s of real
               time; each poll waits at the proxy, parked on its virtual clock, until the test moves that clock after
               Bob's message is stored, so tuwunel answers it at once. */
            _ = try await app.listener.addRule(ProxyMatch(method: .get, path: "^/_matrix/client/v3/events$"), .delay(Self.pollPause, at: .request))

            // Act
            try await app.pressRowButton(FormsCopy.view, ofRoomNamed: name, in: page)
            let preview = try await app.shownPreview(showing: "hello before you join")
            let before = try await scenario.server.membership(of: alice.userID, in: room, as: bob.account)
            _ = try await bob.sendText("said while you look", to: room)
            try await app.listener.advanceClock(by: Self.pollPause)
            try await app.settle("the followed message in the preview") { preview.shownLines.contains { $0.hasSuffix("said while you look") } }
            let shown = preview.shownLines
            await app.act { CapabilityApp.press(preview.actionButton) }
            try await app.settle("the joined room shown") { session.shownRoom == room }

            // Assert
            let member = try await scenario.server.membership(of: alice.userID, in: room, as: bob.account)
            let history = try await bob.stateHistory(in: room).all("m.room.member", stateKey: alice.userID.rawValue)
            #expect(shown.prefix(3) == [name, "Open to all readers", FormsCopy.members(1)])
            #expect(shown.contains { $0.hasSuffix(": hello before you join") })
            #expect(before?.string("membership") == nil)
            #expect(preview.actionButton.title == FormsCopy.join)
            #expect(member?.string("membership") == "join")
            #expect(history.values("membership") == ["join"])
            #expect(window.shownForm(RoomPreviewPageController.self) == nil)
            #expect(app.prompts.confirmations.isEmpty)
        }
    }

    /// Bob makes a public room that is not world-readable. A matrix.to link to it opens Alice's preview with no question:
    /// the room's name and member count and "Join to see messages", and no message; Join joins her at tuwunel.
    @Test func linkToAnUnjoinedRoomOpensItsPreviewThenJoins() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let name = scenario.server.ownName("Porch")
            let room = try await scenario.server.createRoom(as: bob.account, CapabilityRoomSetup(name: name, joinRule: .publicRoom))
            _ = try await bob.sendText("members only words", to: room)
            let app = try await scenario.launchApp()
            let session = try await app.signIn(alice)
            let window = try app.window
            let text = "https://matrix.to/#/\(room.rawValue)?via=\(scenario.server.serverName)"
            guard let link = DirectoryAddress.link(text) else {
                Issue.record("\(text) is not a room link")
                return
            }

            // Act
            await app.act { window.navigate(to: .link(session.surface.key, link)) }
            let preview = try await app.shownPreview(showing: L10nText.joinToSee)
            let before = try await scenario.server.membership(of: alice.userID, in: room, as: bob.account)
            let shown = preview.shownLines
            await app.act { CapabilityApp.press(preview.actionButton) }
            try await app.settle("the joined room shown") { session.shownRoom == room }

            // Assert
            let member = try await scenario.server.membership(of: alice.userID, in: room, as: bob.account)
            #expect(shown == [name, FormsCopy.members(1), L10nText.joinToSee])
            #expect(before?.string("membership") == nil)
            #expect(member?.string("membership") == "join")
            #expect(app.prompts.confirmations.isEmpty)
        }
    }
}

/// The preview's words the tests look for.
private enum L10nText {
    /// "Join to see messages".
    static let joinToSee = "Join to see messages"
}

extension CapabilityApp {
    /// The preview sheet the window shows, once a line of it ends with `text`.
    func shownPreview(showing text: String) async throws -> RoomPreviewPageController {
        let window = try window
        try await settle("the preview sheet showing \(text)") {
            window.shownForm(RoomPreviewPageController.self).map { page in
                page.view.layoutSubtreeIfNeeded()
                return page.shownLines.contains { $0.hasSuffix(text) }
            } == true
        }
        guard let page = window.shownForm(RoomPreviewPageController.self) else {
            throw CapabilityFailure.noForm("the preview sheet")
        }
        return page
    }
}

import AppKit
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// What the conversation offers follows what the room allows (the owner's rule; acceptance defects B16-17 D5, B13 1 and
/// 2, B23 3): no message box where the account may not post, and it comes back when the room lets it; a room another
/// member replaced shows Join New Room in the message box's place, which joins the new room and opens it, and the room
/// list then shows the new room and not the old; Delete on another person's message where the account's power reaches
/// the room's redaction level, and not below it.
///
/// Breakage (recorded 2026-11-13): the message box shown in every joined room, nothing offered in a replaced room, and
/// Delete offered only on the account's own messages, as before these tests.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RoomPostingCapabilityTests {
    /// In Bob's room only level 50 may post and Alice has 0: her window shows the read-only line and no message box; when
    /// Bob lets everyone post while the room is open, the message box comes back.
    @Test func messageBoxFollowsTheRoomsRightToPost() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Announcements", members: [alice])
            _ = try await bob.sendText("Welcome", to: room)
            try await Self.edit(room, by: bob) { $0["events_default"] = 50 }
            let app = try await scenario.launchApp()
            let session = try await app.signIn(alice)
            let window = try app.window
            try await app.settle("the room in the list") { session.listModel.content.items.contains { $0.id == room } }

            // Act
            await app.act { session.open(room, origin: .keyboard) }
            try await app.settle("the read-only line") { Self.line(of: window) == "You can't send messages in this conversation." }
            try await Self.edit(room, by: bob) { $0["events_default"] = 0 }
            try await app.settle("the message box back") {
                if case .composer = window.pane.standing { window.pane.composer != nil } else { false }
            }

            // Assert
            #expect(Self.line(of: window) == nil)
        }
    }

    /// Bob upgrades the room over the API while Alice has it open: her window shows the replaced line with Join New Room
    /// in place of the message box; pressing it joins her to the new room at tuwunel and shows it, and the room list
    /// lists the new room and no longer the old.
    @Test func replacedRoomOffersGoToNewRoomWhichJoinsAndOpensIt() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createPublicRoom(named: "Plans")
            try await scenario.server.join(alice, to: room)
            let app = try await scenario.launchApp()
            let session = try await app.signIn(alice)
            try await app.open(room)
            let window = try app.window

            // Act
            let successor = try await Self.upgrade(room, by: bob)
            try await app.settle("Join New Room offered") { Self.offers(.joinNewRoom, in: window) }
            let line = Self.line(of: window)
            let bar = try #require(window.pane.standingBar)
            await app.act { CapabilityApp.press(bar.joinNewRoomButton) }
            try await app.settle("the new room shown") { session.shownRoom?.rawValue == successor }
            try await app.settle("the list showing the new room and not the old") {
                let listed = session.listModel.content.items.map(\.id.rawValue)
                return listed.contains(successor) && !listed.contains(room.rawValue)
            }

            // Assert
            #expect(line == "This conversation was replaced by a new one. The conversation continues there.")
            #expect(app.prompts.informations.isEmpty, "\(app.prompts.informations)")
            let joined = try await scenario.server.joinedRooms(of: alice).map(\.rawValue)
            #expect(joined.contains(successor))
        }
    }

    /// Bob upgrades his invite-only room. tuwunel does not show a non-member the new room's summary, so the window cannot
    /// tell that the new room needs an invitation and leaves the answer to the server: Join New Room asks to join, and
    /// the server's refusal is said in a message while the window stays on the old room.
    @Test func replacedInviteOnlyRoomSaysTheServersRefusal() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            let session = try await app.signIn(alice)
            try await app.open(room)
            let window = try app.window

            // Act
            let successor = try await Self.upgrade(room, by: bob)
            try await app.settle("Join New Room offered") { Self.offers(.joinNewRoom, in: window) }
            let bar = try #require(window.pane.standingBar)
            await app.act { CapabilityApp.press(bar.joinNewRoomButton) }
            try await app.settle("the refusal told") { !app.prompts.informations.isEmpty }

            // Assert
            #expect(session.shownRoom == room)
            #expect(try await !scenario.server.joinedRooms(of: alice).map(\.rawValue).contains(successor))
        }
    }

    /// Bob makes Alice a moderator: Delete appears on Bob's message, and taking it removes the message at tuwunel; before,
    /// at the default level, it was not offered.
    @Test func moderatorDeletesAnotherPersonsMessage() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let message = try await bob.sendText("Buy cheap watches", to: room)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            try await app.settle("Bob's message shown") { (try? app.shownItem(message)) != nil }
            let offeredAtZero = app.offeredActions(on: message)

            // Act
            try await scenario.server.setPowerLevel(of: alice.userID, to: 50, in: room, as: bob.account)
            try await app.settle("Delete offered on Bob's message") { app.offeredActions(on: message).contains("Delete") }
            try await app.perform(.delete, on: message)
            try await app.settle("Bob's message removed at tuwunel", untilAsync: {
                (try? await scenario.server.messageEvents(of: room, as: bob.account))?.first { $0.event == message }?.redacted == true
            })

            // Assert
            #expect(!offeredAtZero.contains("Delete"), "\(offeredAtZero)")
            let redaction = try await scenario.server.messageEvents(of: room, as: bob.account).first { $0.redacts == message }
            #expect(redaction?.sender == alice.userID)
        }
    }

    /// Whether the pane shows the standing bar with Go to New Room.
    static func offersGoToNewRoom(_ window: MainWindowController) -> Bool {
        offers(.goToNewRoom, in: window)
    }

    /// Whether the pane shows the standing bar with `button`.
    static func offers(_ button: StandingBarButton, in window: MainWindowController) -> Bool {
        guard case .bar(let content) = window.pane.standing else {
            return false
        }
        return content.buttons.contains(button)
    }

    /// The standing bar's line, while the pane shows the bar.
    static func line(of window: MainWindowController) -> String? {
        guard case .bar(let content) = window.pane.standing else {
            return nil
        }
        return content.line
    }

    /// Bob upgrades `room` to the server's default version; the new room's ID.
    static func upgrade(_ room: RoomId, by bob: CapabilityCounterpart) async throws -> String {
        let capabilities = try await bob.request(.get, "/_matrix/client/v3/capabilities").requiring(path: "capabilities")
        let object = try #require(try JSONSerialization.jsonObject(with: Data(capabilities.body.utf8)) as? [String: Any])
        let version = try #require(((object["capabilities"] as? [String: Any])?["m.room_versions"] as? [String: Any])?["default"] as? String)
        let path = "/_matrix/client/v3/rooms/\(escaped(room.rawValue))/upgrade"
        let answer = try await bob.request(.post, path, body: ["new_version": .string(version)]).requiring(path: path)
        let upgraded = try #require(try JSONSerialization.jsonObject(with: Data(answer.body.utf8)) as? [String: Any])
        return try #require(upgraded["replacement_room"] as? String)
    }

    /// Bob changes `room`'s power levels with `change`, keeping the rest.
    static func edit(_ room: RoomId, by bob: CapabilityCounterpart, _ change: (inout [String: Any]) -> Void) async throws {
        let path = "/_matrix/client/v3/rooms/\(escaped(room.rawValue))/state/m.room.power_levels"
        let answer = try await bob.request(.get, path).requiring(path: path)
        var levels = try #require(try JSONSerialization.jsonObject(with: Data(answer.body.utf8)) as? [String: Any])
        change(&levels)
        let content = try JSONDocument.parse(try JSONSerialization.data(withJSONObject: levels)).root.value()
        try await bob.setState("m.room.power_levels", content: content, in: room)
    }

    /// `text` escaped as one path segment.
    static func escaped(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? text
    }
}

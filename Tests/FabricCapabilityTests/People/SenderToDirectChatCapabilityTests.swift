import AppKit
import FabricAppRole
import FabricCore
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// From a message in a room to the sender's profile and on to the direct chat (DESIGN 3.13.3, Slack's path), through the
/// app as it ships, against tuwunel and Synapse. Bob writes in a room Alice shares with him; she already has a direct
/// chat with him. A click on his picture in the message (the window's own hit test at the point, then mouse-down and
/// mouse-up on what it returns, as AppKit routes a click) opens his profile: the card where a real click lands (its point
/// is the event AppKit is delivering, which a test window never gets, so here the person page opens, as for a command;
/// the real-app row sees the card), and its Message shows the chat she has. Whether anything was created is read at
/// the server (her joined rooms, her `m.direct`) and in Bob's invitations.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SenderToDirectChatCapabilityTests {
    /// A click on Bob's picture opens his profile naming him; Message shows the direct chat Alice has with him, and
    /// nothing is created on the server.
    @Test(arguments: HomeserverKind.allCases) func clickOnTheSendersPictureLeadsToTheExistingDirectChat(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            let chat = try await app.startDirectMessage(with: bob.user)
            _ = try await bob.join(chat.rawValue)
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            try await app.open(room)
            let said = try await bob.sendText("Lunch at noon?", to: room)
            let window = try app.window
            try await app.settle("Bob's message in the room") { (try? app.rowView(of: said, in: .conversation)) != nil }
            let joinedBefore = try await scenario.server.joinedRooms(of: alice)
            let directBefore = try await scenario.server.directChats(of: alice)
            let row = try app.rowView(of: said, in: .conversation)
            let host = try #require(window.window)
            host.layoutIfNeeded()

            // Act
            let hit = Self.click(row.senderPictureTarget, in: host)
            try await app.settle("Bob's profile") { window.details.panel?.content.userID == bob.user.rawValue }
            let profile = try #require(window.details.panel)
            let message = try #require(profile.view.descendants(of: NSButton.self).first { $0.accessibilityLabel() == "Message" })
            let session = try app.session
            await app.act { message.performClick(nil) }
            try await app.settle("the existing chat shown") { session.shownRoom == chat }

            // Assert
            #expect(hit === row.senderPictureTarget, "the press reached \(String(describing: hit))")
            #expect(try await scenario.server.joinedRooms(of: alice).count == joinedBefore.count)
            #expect(try await scenario.server.directChats(of: alice) == directBefore)
            #expect(try await bob.invitedRooms().isEmpty)
        }
    }

    /// A left click at the centre of `target` as AppKit routes it in `window`: the window's hit test there, then
    /// mouse-down and mouse-up on the view it returns, which is returned. The composed window is never ordered in, so
    /// the events cannot travel through `NSApp.sendEvent` (docs/TESTING.md 2). The press goes only to a sender's click
    /// target: the table's own mouse-down tracks the mouse until a real mouse-up, which never comes to a test.
    static func click(_ target: NSView, in window: NSWindow) -> NSView? {
        let centre = target.convert(CGPoint(x: target.bounds.midX, y: target.bounds.midY), to: nil)
        let events = [NSEvent.EventType.leftMouseDown, .leftMouseUp].compactMap { type in
            NSEvent.mouseEvent(
                with: type, location: centre, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)
        }
        guard events.count == 2 else {
            return nil
        }
        let hit = window.contentView?.hitTest(events[0].locationInWindow)
        if let target = hit as? SenderTargetView {
            target.mouseDown(with: events[0])
            target.mouseUp(with: events[1])
        }
        return hit
    }
}

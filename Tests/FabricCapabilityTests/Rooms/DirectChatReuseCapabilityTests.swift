import AppKit
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Starting a direct chat with someone the account already has one with, through the app as it ships: Alice signs in
/// through the window and made her chat with Bob through File › New Message; Bob is a nio client of the same server.
/// Whether anything was created is read at tuwunel (Alice's joined rooms, her `m.direct`) and in Bob's nio sync (his
/// invitations); the window shows the chat it chose.
///
/// Breakage (recorded 2026-11-13): with the window's `openDirectMessage` recording `sync.openDM` without looking for
/// the existing chat, a profile's Message made a second room with Bob and invited him to it, and with New Message's
/// lookup (`RoomLinks.conversation`) answering none, New Message did too: the reuse tests rest with the new room shown
/// instead of the old one.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct DirectChatReuseCapabilityTests {
    /// Alice has a chat with Bob, looks at another room, and starts New Message to Bob again: as soon as Bob is in "To:"
    /// the card shows that chat's history under the pane, and the message she sends goes into it; tuwunel and Bob's nio
    /// show nothing new before or after (no room, no invitation, `m.direct` as it was), and the pane became the chat.
    @Test func newMessageToSomeoneWithAChatOpensItAndCreatesNothing() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let (app, alice, bob, chat) = try await Self.aliceWithAChat(in: scenario)
            let elsewhere = try await bob.createRoom(named: "Plans", members: [alice])
            try await app.open(elsewhere)
            let joinedBefore = try await scenario.server.joinedRooms(of: alice)
            let directBefore = try await scenario.server.directChats(of: alice)
            let session = try app.session
            let window = try app.window

            // Act
            let pane = try await app.openNewMessage()
            try await app.choose(bob.user, in: pane)
            try await app.settle("the chat's history under the pane") { session.shownRoom == chat && window.newMessage != nil && window.pane.composer != nil }
            let joinedWhileChosen = try await scenario.server.joinedRooms(of: alice)
            let composer = try await app.composerUnderNewMessage()
            await app.send("Back again", from: composer)
            try await app.settle("the pane became the chat") {
                window.newMessage == nil && ((try? app.shownMessages())?.contains { $0.text == "Back again" } ?? false)
            }

            // Assert
            #expect(joinedWhileChosen.count == joinedBefore.count)
            #expect(try await scenario.server.joinedRooms(of: alice).sorted { $0.rawValue < $1.rawValue } == joinedBefore.sorted { $0.rawValue < $1.rawValue })
            #expect(try await scenario.server.directChats(of: alice) == directBefore)
            #expect(directBefore[bob.user.rawValue] == [chat])
            #expect(try await bob.invitedRooms().isEmpty)
            #expect(session.shownRoom == chat)
        }
    }

    /// The same from Bob's person page: Message opens the chat Alice has with him (pressed through Accessibility) and
    /// nothing is created at tuwunel.
    @Test func messageOnAPersonPageOpensTheChatAndCreatesNothing() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let (app, alice, bob, chat) = try await Self.aliceWithAChat(in: scenario)
            let elsewhere = try await bob.createRoom(named: "Plans", members: [alice])
            try await app.open(elsewhere)
            let joinedBefore = try await scenario.server.joinedRooms(of: alice)
            let directBefore = try await scenario.server.directChats(of: alice)
            _ = try await app.openProfile(of: bob.user)
            let window = try app.window
            let message = try #require(window.details.panel?.view.descendants(of: NSButton.self).first { $0.accessibilityLabel() == "Message" })

            // Act
            let session = try app.session
            await app.act { _ = message.accessibilityPerformPress() }
            try await app.settle("the existing chat shown") { session.shownRoom == chat }

            // Assert
            #expect(try await scenario.server.joinedRooms(of: alice).count == joinedBefore.count)
            #expect(try await scenario.server.directChats(of: alice) == directBefore)
            #expect(try await bob.invitedRooms().isEmpty)
        }
    }

    /// Bob left the chat: New Message to him makes a new direct chat, encrypted, with Bob invited as direct and listed
    /// under him in `m.direct`, since a message in the old room would reach no one. Bob's leave is written straight at
    /// tuwunel: nio's own leave rejects tuwunel's empty answer.
    @Test func newMessageAfterThePersonLeftCreatesANewChat() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let (app, alice, bob, chat) = try await Self.aliceWithAChat(in: scenario)
            try await scenario.server.setState("m.room.member", stateKey: bob.user.rawValue, content: ["membership": "leave"], in: chat, as: bob.account)
            let session = try app.session
            try await app.settle("Bob's leave read", untilAsync: { await session.surface.links.directChat(with: bob.user) == .none })

            // Act
            let created = try await app.startDirectMessage(with: bob.user)

            // Assert
            try await Self.expectNewChat(created, besides: chat, alice: alice, bob: bob, scenario: scenario)
        }
    }

    /// Carol joined the chat, so it is a group now: New Message to Bob makes a new direct chat with him alone.
    @Test func newMessageAfterTheChatGrewCreatesANewChat() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let (app, alice, bob, chat) = try await Self.aliceWithAChat(in: scenario)
            let carol = try await scenario.server.registerUser(prefix: "carol")
            try await bob.invite(carol.userID, to: chat)
            try await scenario.server.join(carol, to: chat)
            let session = try app.session
            try await app.settle("Carol's join read", untilAsync: { await session.surface.links.directChat(with: bob.user) == .none })

            // Act
            let created = try await app.startDirectMessage(with: bob.user)

            // Assert
            try await Self.expectNewChat(created, besides: chat, alice: alice, bob: bob, scenario: scenario)
        }
    }

    /// Alice left the chat: New Message to Bob makes a new one rather than opening a room she is no longer in.
    @Test func newMessageAfterTheAccountLeftCreatesANewChat() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let (app, alice, bob, chat) = try await Self.aliceWithAChat(in: scenario)
            try await app.leaveShownRoom()

            // Act
            let created = try await app.startDirectMessage(with: bob.user)

            // Assert
            try await Self.expectNewChat(created, besides: chat, alice: alice, bob: bob, scenario: scenario)
        }
    }

    /// Alice signed in with a direct chat with Bob made through New Message, Bob joined, the chat shown.
    private static func aliceWithAChat(in scenario: CapabilityScenario) async throws -> (CapabilityApp, TestAccount, CapabilityCounterpart, RoomId) {
        let bob = try await scenario.server.counterpart(prefix: "bob")
        let alice = try await scenario.server.registerUser(prefix: "alice")
        let app = try await scenario.launchApp()
        _ = try await app.signIn(alice)
        let chat = try await app.startDirectMessage(with: bob.user)
        _ = try await bob.join(chat.rawValue)
        try await app.settle("the chat listed as direct") {
            (try? app.session.listModel.content.items.first { $0.id == chat }?.directness) == .direct
        }
        return (app, alice, bob, chat)
    }

    /// `created` is a new direct chat besides `chat`: Alice is in it, Bob is invited as direct, its state is encrypted,
    /// and Alice's `m.direct` lists it under Bob. Bob's invitation is read in the room's state at tuwunel: nio's sync
    /// rejects tuwunel's answer once Bob left a room.
    private static func expectNewChat(
        _ created: RoomId, besides chat: RoomId, alice: TestAccount, bob: CapabilityCounterpart, scenario: CapabilityScenario
    ) async throws {
        let state = try await scenario.server.state(of: created, as: alice)
        let direct = try await scenario.server.directChats(of: alice)
        #expect(created != chat)
        #expect(try await scenario.server.joinedRooms(of: alice).contains(created))
        #expect(state.member(bob.user)?.string("membership") == "invite")
        #expect(state.member(bob.user)?.flag("is_direct") == true)
        #expect(state.latest("m.room.encryption")?.string("algorithm") == "m.megolm.v1.aes-sha2")
        #expect(direct[bob.user.rawValue]?.contains(created) == true)
    }
}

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

/// New Message through the app as it ships, against tuwunel, as Slack's "New message" works: Alice signs in through the
/// window, chooses people in "To:" (by name from the suggestions, or by Matrix ID), and writes in the composer under the
/// pane. Nothing exists on the server until her first message: what was made is read at tuwunel (Alice's joined rooms
/// and `m.direct`, the room's state and messages) and in the other people's nio sync (their invitations).
///
/// Breakages (recorded 2026-11-13), one per test: with the first send handing nothing to the starter (`ComposerController`
/// sending only into a room), the chat or group is never made and the first two tests rest before it; with Start Chat's
/// creation on choosing a person put back, the room exists before the message (the third test's checks before the send
/// fail); and with a refused creation consuming the text, the fourth's composer is empty.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct NewMessageCapabilityTests {
    /// Alice types the first name Bob and Carol share: Bob, who shares a room with her, is suggested before Carol, whom
    /// only tuwunel's directory lists, each with the Matrix ID; an Accessibility press on Carol's row chooses her and the
    /// composer appears under the pane, and nothing exists at tuwunel or in Carol's sync yet. Her first message makes the
    /// direct chat: encrypted, Carol invited as direct, listed under Carol in `m.direct`, the message in it; the pane
    /// becomes that chat.
    @Test func typingANameAndSendingTheFirstMessageMakesTheChat() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let pat = scenario.server.tenant.name("Pat")
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let carol = try await scenario.server.counterpart(prefix: "carol")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            try await bob.setDisplayName("\(pat) Lindqvist")
            try await carol.setDisplayName("\(pat) Okafor")
            try await carol.createPublicRoom(named: scenario.server.tenant.name("Lobby"))
            let team = try await bob.createRoom(named: "Team", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(team)
            let joinedBefore = try await scenario.server.joinedRooms(of: alice)
            let session = try app.session
            let window = try app.window
            let pane = try await app.openNewMessage()

            // Act
            try await app.typeTo(pat, in: pane)
            try await app.settle("the suggestions for \(pat)") {
                pane.view.layoutSubtreeIfNeeded()
                return pane.picker.panel.searching == nil && pane.picker.panel.suggestions.count >= 2
            }
            let suggested = pane.picker.panel.suggestions
            let carolRow = try #require(suggested.firstIndex { $0.user == carol.user }.map { pane.picker.panel.rows[$0] })
            await app.act { _ = carolRow.accessibilityPerformPress() }
            let composer = try await app.composerUnderNewMessage()
            let joinedBeforeSend = try await scenario.server.joinedRooms(of: alice)
            let carolInvitedBeforeSend = try await carol.invitedRooms()
            let directBeforeSend = try await scenario.server.directChats(of: alice)
            await app.send("Hello Pat", from: composer)
            try await app.settle("the new chat shown") { window.newMessage == nil && session.shownRoom != nil && session.shownRoom != team }
            let room = try #require(session.shownRoom)

            // Assert
            let state = try await scenario.server.state(of: room, as: alice)
            #expect(suggested.prefix(2).map(\.user) == [bob.user, carol.user])
            #expect(suggested.prefix(2).allSatisfy { $0.showsUserID })
            #expect(joinedBeforeSend.count == joinedBefore.count)
            #expect(carolInvitedBeforeSend.isEmpty)
            #expect(directBeforeSend.isEmpty)
            #expect(state.member(carol.user)?.string("membership") == "invite")
            #expect(state.member(carol.user)?.flag("is_direct") == true)
            #expect(state.latest("m.room.encryption")?.string("algorithm") == "m.megolm.v1.aes-sha2")
            #expect(try await scenario.server.directChats(of: alice)[carol.user.rawValue] == [room])
            #expect(try await carol.invitedRooms() == [room.rawValue])
            #expect(try app.shownMessages().contains { $0.text == "Hello Pat" })
        }
    }

    /// Alice adds Bob and Carol by their Matrix IDs: nothing exists at tuwunel or in either one's sync before she
    /// writes; her first message makes one private, encrypted group inviting both, which `m.direct` does not list, with
    /// her message in it.
    @Test func severalPeopleStartAGroupWithTheFirstMessage() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let carol = try await scenario.server.counterpart(prefix: "carol")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            let joinedBefore = try await scenario.server.joinedRooms(of: alice)
            let session = try app.session
            let window = try app.window
            let pane = try await app.openNewMessage()

            // Act
            try await app.choose(bob.user, in: pane)
            try await app.choose(carol.user, in: pane)
            try await app.settle("the composer for both") { window.pane.newConversationComposer != nil && pane.people == [bob.user, carol.user] }
            let composer = try await app.composerUnderNewMessage()
            let joinedBeforeSend = try await scenario.server.joinedRooms(of: alice)
            let invitedBeforeSend = (try await bob.invitedRooms(), try await carol.invitedRooms())
            await app.send("Hello both", from: composer)
            try await app.settle("the group shown") { window.newMessage == nil && session.shownRoom != nil }
            let room = try #require(session.shownRoom)

            // Assert
            let state = try await scenario.server.state(of: room, as: alice)
            #expect(joinedBeforeSend.count == joinedBefore.count)
            #expect(invitedBeforeSend.0.isEmpty && invitedBeforeSend.1.isEmpty)
            #expect(try await scenario.server.joinedRooms(of: alice).count == joinedBefore.count + 1)
            #expect(state.member(bob.user)?.string("membership") == "invite")
            #expect(state.member(carol.user)?.string("membership") == "invite")
            #expect(state.member(bob.user)?.flag("is_direct") != true)
            #expect(state.latest("m.room.join_rules")?.string("join_rule") == "invite")
            #expect(state.latest("m.room.encryption")?.string("algorithm") == "m.megolm.v1.aes-sha2")
            #expect(try await scenario.server.directChats(of: alice).values.allSatisfy { !$0.contains(room) })
            #expect(try await bob.invitedRooms() == [room.rawValue])
            #expect(try app.shownMessages().contains { $0.text == "Hello both" })
        }
    }

    /// Alice chooses Bob, with whom she has no chat, and leaves without writing: tuwunel and Bob's sync show no room and
    /// no invitation, and the conversation shown before shows again.
    @Test func choosingSomeoneAndLeavingCreatesNothing() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let team = try await bob.createRoom(named: "Team", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(team)
            let joinedBefore = try await scenario.server.joinedRooms(of: alice)
            let session = try app.session
            let window = try app.window
            let pane = try await app.openNewMessage()

            // Act
            try await app.choose(bob.user, in: pane)
            _ = try await app.composerUnderNewMessage()
            await app.pressInTo(#selector(NSResponder.cancelOperation(_:)), in: pane)
            try await app.settle("the room shown before") { window.newMessage == nil && session.shownRoom == team }

            // Assert
            #expect(try await scenario.server.joinedRooms(of: alice).count == joinedBefore.count)
            #expect(try await scenario.server.directChats(of: alice).isEmpty)
            #expect(try await bob.invitedRooms().isEmpty)
        }
    }

    /// tuwunel refuses the chat's creation (the proxy answers `createRoom` with `M_FORBIDDEN`): the pane stays, the text
    /// is back in the composer with the reason, and nothing exists at tuwunel or in Bob's sync.
    @Test func refusedFirstSendKeepsThePaneAndTheText() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            let joinedBefore = try await scenario.server.joinedRooms(of: alice)
            let window = try app.window
            let pane = try await app.openNewMessage()
            try await app.choose(bob.user, in: pane)
            let composer = try await app.composerUnderNewMessage()
            let refusal: JSONValue = ["errcode": "M_FORBIDDEN", "error": "refused by the test"]
            _ = try await app.listener.addRule(
                .exactPath("/_matrix/client/v3/createRoom", method: .post), .replace(ReplacementResponse(status: 403, body: .json(refusal)), forward: .never), times: 5)

            // Act
            await app.send("Hello Bob", from: composer)
            try await app.settle("the text back with the reason") { composer.notice != nil && !composer.textView.string.isEmpty }

            // Assert
            #expect(composer.textView.string == "Hello Bob")
            #expect(composer.notice == .conversationNotStarted("You are not allowed to do that here."))
            #expect(window.newMessage != nil)
            #expect(window.pane.newConversationComposer === composer)
            #expect(try await scenario.server.joinedRooms(of: alice).count == joinedBefore.count)
            #expect(try await bob.invitedRooms().isEmpty)
        }
    }

    /// A name that finds no one at tuwunel says so; Return makes a grey chip, the card shows no composer, and Return in
    /// the emptied field says why it does not move on.
    @Test func aNameThatFindsNoOneSaysSoAndShowsNoComposer() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            let window = try app.window
            let pane = try await app.openNewMessage()
            let nobody = scenario.server.tenant.name("Nobody")

            // Act
            try await app.typeTo(nobody, in: pane)
            try await app.settle("the search for \(nobody)") {
                pane.view.layoutSubtreeIfNeeded()
                return pane.picker.panel.notice != nil
            }
            let notice = pane.picker.panel.notice?.filter { $0 != "\u{2068}" && $0 != "\u{2069}" }
            await app.pressInTo(#selector(NSResponder.insertNewline(_:)), in: pane)
            await app.pressInTo(#selector(NSResponder.insertNewline(_:)), in: pane)

            // Assert
            #expect(notice == "No one found. Type their full Matrix ID, such as @name:\(scenario.server.serverName).")
            #expect(pane.field.tokens.map(\.isUnknown) == [true])
            #expect(pane.notice.stringValue == "A name in To: finds no one. Remove it, or type the person's full Matrix ID.")
            #expect(window.pane.newConversationComposer == nil)
            #expect(window.pane.composer == nil)
        }
    }
}

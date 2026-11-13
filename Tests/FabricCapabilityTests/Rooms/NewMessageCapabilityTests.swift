import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// New Message's To field through the app as it ships, against tuwunel: Alice signs in through the window and starts
/// conversations from File › New Message by typing a name and choosing a suggestion, by typing a Matrix ID, and with
/// several people. What was made is read at tuwunel (the room's state, Alice's joined rooms and `m.direct`).
///
/// Breakage (recorded 2026-11-13): with New Message's pane gone back to the old Matrix ID sheet, File › New Message
/// shows no pane and each test rests before it.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct NewMessageCapabilityTests {
    /// Alice types the first name Bob and Carol share: the suggestions list Bob, who shares a room with her, before Carol,
    /// whom only tuwunel's directory lists, each with the user ID; an Accessibility press on Carol's row chooses her and
    /// a press on Start Chat makes the direct chat: tuwunel holds Carol invited as direct to an encrypted room that
    /// Alice's `m.direct` lists under Carol, and the window shows it.
    @Test func typingANameSuggestsPeopleAndAPressStartsTheChat() async throws {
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
            let session = try app.session
            await app.act { _ = pane.startButton.accessibilityPerformPress() }
            try await app.settle("the new chat shown") { session.shownRoom != nil && session.shownRoom != team }
            let room = try #require(session.shownRoom)

            // Assert
            let state = try await scenario.server.state(of: room, as: alice)
            #expect(suggested.prefix(2).map(\.user) == [bob.user, carol.user])
            #expect(suggested.prefix(2).allSatisfy { $0.showsUserID })
            #expect(state.member(carol.user)?.string("membership") == "invite")
            #expect(state.member(carol.user)?.flag("is_direct") == true)
            #expect(state.latest("m.room.encryption")?.string("algorithm") == "m.megolm.v1.aes-sha2")
            #expect(try await scenario.server.directChats(of: alice)[carol.user.rawValue] == [room])
            #expect(try app.window.newMessage == nil)
        }
    }

    /// Alice adds Bob and Carol by their Matrix IDs and starts: one private, encrypted group inviting both, which her
    /// `m.direct` does not list, and the window shows it.
    @Test func severalPeopleStartAPrivateEncryptedGroup() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let carol = try await scenario.server.counterpart(prefix: "carol")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            let pane = try await app.openNewMessage()
            let joinedBefore = try await scenario.server.joinedRooms(of: alice)

            // Act
            for person in [bob.user, carol.user] {
                try await app.typeTo(person.rawValue, in: pane)
                await app.pressInTo(#selector(NSResponder.insertNewline(_:)), in: pane)
            }
            let session = try app.session
            await app.pressInTo(#selector(NSResponder.insertNewline(_:)), in: pane)
            try await app.settle("the group shown") {
                pane.view.layoutSubtreeIfNeeded()
                return session.shownRoom != nil
            }
            let room = try #require(session.shownRoom)

            // Assert
            let state = try await scenario.server.state(of: room, as: alice)
            let joined = try await scenario.server.joinedRooms(of: alice)
            #expect(joined.count == joinedBefore.count + 1)
            #expect(state.member(bob.user)?.string("membership") == "invite")
            #expect(state.member(carol.user)?.string("membership") == "invite")
            #expect(state.member(bob.user)?.flag("is_direct") != true)
            #expect(state.latest("m.room.join_rules")?.string("join_rule") == "invite")
            #expect(state.latest("m.room.encryption")?.string("algorithm") == "m.megolm.v1.aes-sha2")
            #expect(try await scenario.server.directChats(of: alice).values.allSatisfy { !$0.contains(room) })
        }
    }

    /// A name that finds no one at tuwunel says so; Return makes a grey chip, and Start Chat says why and creates
    /// nothing at tuwunel.
    @Test func aNameThatFindsNoOneSaysSoAndCreatesNothing() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            let pane = try await app.openNewMessage()
            let nobody = scenario.server.tenant.name("Nobody")
            let joinedBefore = try await scenario.server.joinedRooms(of: alice)

            // Act
            try await app.typeTo(nobody, in: pane)
            try await app.settle("the search for \(nobody)") {
                pane.view.layoutSubtreeIfNeeded()
                return pane.picker.panel.notice != nil
            }
            let notice = pane.picker.panel.notice?.filter { $0 != "\u{2068}" && $0 != "\u{2069}" }
            await app.pressInTo(#selector(NSResponder.insertNewline(_:)), in: pane)
            await app.act { _ = pane.startButton.accessibilityPerformPress() }

            // Assert
            #expect(notice == "No one found. Type their full Matrix ID, such as @name:\(scenario.server.serverName).")
            #expect(pane.field.tokens.map(\.isUnknown) == [true])
            #expect(pane.notice.stringValue == "A name in To: finds no one. Remove it, or type the person's full Matrix ID.")
            #expect(try await scenario.server.joinedRooms(of: alice).count == joinedBefore.count)
            #expect(try await scenario.server.directChats(of: alice).isEmpty)
        }
    }
}

import AppKit
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// People search through the app as it ships (PLAN W15.2; trace row CAP-people-search): File › New Group or Room's
/// People step of the composed window, whose suggestions come from the account's people search (the local people and
/// tuwunel's user directory), against tuwunel and nio. The oracle is tuwunel's own user directory, searched as Alice
/// straight at the server, and the invitation nio's sync brings the person the user picked.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct PeopleSearchCapabilityTests {
    /// Bob shares a room with Alice; Carol shares none and is known only to the server's user directory (she created a
    /// public room). Both are named after the tenant's own "Pat", so no other test's user matches. Alice types "Pat"
    /// in the People step: the suggestions are Bob (known here) first, then Carol, exactly the people tuwunel's
    /// directory lists for Alice; ↓ and Return pick Carol, Create makes the room, and tuwunel holds Carol invited to it
    /// while nio's next sync offers Carol the invitation.
    @Test func peopleSearchSuggestsWhomTuwunelsDirectoryListsAndInvitesThePick() async throws {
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
            let (sheet, model) = try await app.openNewGroup()
            await app.act {
                sheet.nameBox?.text = "Trip"
                sheet.next()
                sheet.next()
            }

            // Act
            try await app.typePeople(pat, in: sheet)
            try await app.settle("the suggestions for \(pat)") {
                try? app.drawForm()
                return sheet.picker?.panel.isHidden == false && sheet.picker?.panel.searching == nil
                    && (sheet.picker?.panel.suggestions.count ?? 0) >= 2
            }
            let suggested = sheet.picker?.panel.suggestions ?? []
            let carolAt = suggested.firstIndex { $0.user == carol.user } ?? 0
            for _ in 0..<carolAt {
                try await app.pressInPeople(#selector(NSResponder.moveDown(_:)), in: sheet)
            }
            try await app.pressInPeople(#selector(NSResponder.insertNewline(_:)), in: sheet)
            let chips = sheet.picker?.field.tokens.compactMap(\.user)
            await app.act { sheet.createPressed() }
            try await app.settle("the created room") {
                if case .created = model.state { true } else { false }
            }
            guard case .created(let room) = model.state else {
                throw CapabilityFailure.rested("the created room", report: "\(model.state)")
            }

            // Assert
            let directory = try await scenario.server.directory(matching: pat, as: alice)
            let invited = try await scenario.server.member(carol.user, in: room, as: alice)
            let offered = try await carol.invitations()
            #expect(suggested.map(\.user) == [bob.user, carol.user])
            #expect(suggested.map(\.name) == ["\(pat) Lindqvist", "\(pat) Okafor"])
            #expect(Set(directory.map(\.user)) == Set(suggested.map(\.user)))
            #expect(Set(directory.compactMap(\.displayName)) == Set(suggested.compactMap(\.name)))
            #expect(chips == [carol.user])
            #expect(invited.membership == "invite")
            #expect(offered.contains(room.rawValue))
        }
    }
}

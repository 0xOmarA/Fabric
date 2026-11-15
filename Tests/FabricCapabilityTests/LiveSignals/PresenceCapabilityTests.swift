import AppKit
import FabricAppRole
import FabricCore
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Presence through the app as it ships (PLAN W15.2; trace row CAP-presence; DC 12.1 `sync.presence`, `presence.md`;
/// DESIGN 3.3.4, C29): Alice's Show When I'm Online choice in the profile menu decides what tuwunel reports of her and
/// what nio's sync applies; Bob's presence from nio shows as the dot on the person of their one-to-one conversation, and
/// the status he sets shows in his row of the room's members list.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct PresenceCapabilityTests {
    /// Signed in, Alice is online at tuwunel and the profile menu's Show When I'm Online is checked. She chooses it:
    /// tuwunel reports her offline to Bob, and nio's sync applies her offline presence.
    @Test func presenceChoiceFromTheProfileMenuReachesNioAndTuwunel() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.settle("the app at rest") { true }
            let before = try await scenario.server.presence(of: alice.userID, as: bob.account).presence

            // Act
            let wasChecked = try await app.chooseShowOnline()
            try await app.settle("Alice offline at tuwunel", untilAsync: {
                (try? await scenario.server.presence(of: alice.userID, as: bob.account))?.presence == "offline"
            })
            let atNio = try await bob.signals(in: room).presence[alice.userID]

            // Assert
            #expect(before == "online")
            #expect(wasChecked)
            #expect(try await scenario.server.presence(of: alice.userID, as: bob.account).presence == "offline")
            #expect(atNio == "offline")
        }
    }

    /// Bob is away in nio (`unavailable`): tuwunel reports him so to Alice, and the header of their one-to-one
    /// conversation rings his avatar (away). He comes back online and the ring fills (online).
    @Test(arguments: HomeserverKind.allCases) func presenceFromNioShowsOnTheConversationHeader(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Bob", members: [alice])
            try await scenario.server.markDirect(room, with: bob.user, for: alice)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)

            // Act
            try await bob.setPresence("unavailable")
            try await app.settle("Bob away on the header") { (try? app.headerPresence()) == .away }
            let awayAtTuwunel = try await scenario.server.presence(of: bob.user, as: alice).presence
            try await bob.setPresence("online")
            try await app.settle("Bob online on the header") { (try? app.headerPresence()) == .online }
            let onlineAtTuwunel = try await scenario.server.presence(of: bob.user, as: alice).presence

            // Assert
            #expect(awayAtTuwunel == "unavailable")
            #expect(onlineAtTuwunel == "online")
            #expect(try app.headerPresence() == PresenceMark.online)
        }
    }

    /// Bob sets "In a meeting" as his status in another client: tuwunel serves it to Alice, and Bob's row in the room's
    /// members list carries it after his presence, as the row's tooltip and in the label VoiceOver reads ("Online, In a
    /// meeting", DESIGN 3.13.12).
    @Test func statusSetElsewhereShowsInTheMembersRow() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let window = try app.window
            await app.act { window.openConversationDetails(tab: .members) }
            try await app.settle("Bob in the members list") { Self.member(bob.user, in: window) != nil }

            // Act
            try await scenario.server.setPresence("online", status: "In a meeting", of: bob.account)
            try await app.settle("Bob's status in his members row") { Self.member(bob.user, in: window)?.detail == "In a meeting" }
            let atTuwunel = try await scenario.server.presence(of: bob.user, as: alice)
            let row = try Self.cell(of: bob.user, in: window)

            // Assert
            #expect(atTuwunel.statusMessage == "In a meeting")
            #expect(Self.member(bob.user, in: window)?.presence == .online)
            #expect(row.toolTip == "In a meeting")
            #expect(Self.spoken(in: row)?.contains(", Online, In a meeting") == true, "the row reads \(Self.spoken(in: row) ?? "nothing")")
        }
    }

    /// `user`'s row in the Members tab the details sheet shows now; nil while it lists no such member.
    static func member(_ user: UserId, in window: MainWindowController) -> DetailsMember? {
        window.details.feed?.shown?.groups.flatMap(\.members).first { $0.id == user }
    }

    /// What VoiceOver and an outside driver read for a member row: the one element of the cell, a cell (a row a person
    /// chooses), whose label starts with the name; the row view itself is not read.
    static func spoken(in cell: NSView) -> String? {
        cell.subviews.first { $0.isAccessibilityElement() && $0.accessibilityRole() == .cell }?.accessibilityLabel()
    }

    /// The drawn cell of `user`'s row in the Members tab, laid out.
    static func cell(of user: UserId, in window: MainWindowController) throws -> NSView {
        let sheet = try #require(window.details.sheet)
        window.details.sheetWindow?.layoutIfNeeded()
        sheet.members.table.layoutSubtreeIfNeeded()
        let row = try #require(sheet.members.rows.firstIndex { if case .member(let member) = $0 { member.id == user } else { false } })
        let cell = try #require(sheet.members.table.view(atColumn: 0, row: row, makeIfNecessary: true))
        cell.layoutSubtreeIfNeeded()
        return cell
    }
}

import AppKit
import FabricAppRole
import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
@testable import FabricUI
import Foundation
import Testing

/// Room Settings' Permissions, Roles and Addresses through the app as it ships (`m.room.power_levels`,
/// `m.room.canonical_alias`, the room directory): Alice, the room's admin, opens its details' Settings tab; Invite people
/// changed to Moderators and admins, Bob made a Moderator, and a published address set each reach tuwunel, read back
/// through Bob's nio client. Where Alice's level is the default, the cards show the values with no control.
///
/// Breakage (recorded 2026-11-12): the Settings tab without these cards, as it was before these tests (the backends had
/// no control): the app comes to rest before the tab offers them.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RoomPermissionsCapabilityTests {
    /// Alice sets Invite people to Moderators and admins: the room's power levels say `invite` 50, sent by her.
    @Test func permissionChangedInSettingsReachesTuwunel() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await scenario.server.createRoom(as: alice, CapabilityRoomSetup(name: "Plans", members: [bob.account]))
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let tab = try await app.openSettings()
            app.prompts.optionTitles = ["Invite people", "Moderators and admins"]

            // Act
            try await app.pressAdminLink(inCard: "Permissions", of: tab)
            try await app.settle("invite at 50 at tuwunel", untilAsync: {
                (try? await Self.powerLevels(of: room, as: bob))?["invite"] as? Int == 50
            })

            // Assert
            let levels = try await Self.powerLevels(of: room, as: bob)
            let history = try await bob.stateHistory(in: room)
            #expect(levels["invite"] as? Int == 50)
            #expect(history.all("m.room.power_levels").last?.sender == alice.userID)
            #expect(app.prompts.optionQuestions.first?.options.contains("Invite people") == true)
            #expect(app.prompts.optionQuestions.dropFirst().map { $0.options } == [["Everyone", "Moderators and admins", "Admins only", "Custom…"]])
        }
    }

    /// Alice makes Bob a Moderator from the Roles card: the power levels give Bob 50, and the card then lists him.
    @Test func roleGivenInSettingsReachesTuwunel() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await scenario.server.createRoom(as: alice, CapabilityRoomSetup(name: "Plans", members: [bob.account]))
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let tab = try await app.openSettings()
            app.prompts.roleMember = PersonSuggestion(user: bob.user, name: nil, showsUserID: true)
            app.prompts.optionTitle = "Moderator"

            // Act
            try await app.pressAdminAction("Make Someone a Moderator or Admin…", of: tab)
            try await app.settle("Bob at 50 at tuwunel", untilAsync: {
                ((try? await Self.powerLevels(of: room, as: bob))?["users"] as? [String: Any])?[bob.user.rawValue] as? Int == 50
            })
            try await app.settle("Bob listed under Roles") { app.adminRowLabels(of: tab).contains { $0.contains("Moderator") && $0.contains(bob.user.rawValue) } }

            // Assert
            let history = try await bob.stateHistory(in: room)
            #expect(history.all("m.room.power_levels").last?.sender == alice.userID)
        }
    }

    /// Alice publishes an address: the directory resolves it to the room and the room's canonical alias names it.
    @Test func publishedAddressSetInSettingsReachesTuwunel() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await scenario.server.createRoom(as: alice, CapabilityRoomSetup(name: "Plans", members: [bob.account]))
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let tab = try await app.openSettings()
            let alias = "#\(scenario.server.ownName("plans")):\(scenario.server.serverName)"
            app.prompts.textAnswers = [.confirmed(reason: alias)]

            // Act
            try await app.pressAdminLink(inRow: "Published address", of: tab)
            try await app.settle("the room's main address at tuwunel", untilAsync: {
                (try? await scenario.server.state(of: room, as: bob.account))?.latest("m.room.canonical_alias")?.string("alias") == alias
            })

            // Assert
            let state = try await scenario.server.state(of: room, as: bob.account)
            #expect(state.latest("m.room.canonical_alias")?.sender == alice.userID)
            #expect(try await scenario.server.resolve(alias: alias, as: bob.account) == room)
        }
    }

    /// In Bob's room Alice is a Moderator: the Permissions card shows who may do what with no Edit, and the Roles card
    /// lists Bob with no Change and no Add, since changing power levels needs Admin; a member with the default level gets
    /// no Settings tab at all.
    @Test func settingsCardsOfferNoChangeBelowTheLevels() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let carol = try await scenario.server.registerUser(prefix: "carol")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            try await scenario.server.setPowerLevel(of: alice.userID, to: 50, in: room, as: bob.account)
            let other = try await bob.createRoom(named: "Other", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            _ = carol

            // Act
            try await app.open(room)
            let tab = try await app.openSettings()
            try await app.settle("the Permissions, Roles and Addresses cards") { tab.appendix.count >= 3 }
            let permissionsButtons = Self.card("Permissions", of: tab)?.descendants(of: NSButton.self).map(\.title)
            let rolesButtons = Self.card("Roles", of: tab)?.descendants(of: NSButton.self).map(\.title)
            let labels = app.adminRowLabels(of: tab)
            try await app.open(other)
            let window = try app.window
            await app.act { window.openConversationDetails() }
            try await app.settle("the other room's details") { window.details.sheet != nil && window.details.room == other }

            // Assert
            #expect(permissionsButtons == [], "\(String(describing: permissionsButtons))")
            #expect(rolesButtons == [], "\(String(describing: rolesButtons))")
            #expect(labels.contains { $0.hasPrefix("Invite people") })
            #expect(labels.contains { $0.contains(bob.user.rawValue) && ($0.contains("Admin") || $0.contains("Creator")) }, "\(labels)")
            #expect(window.details.sheet?.settings == nil)
        }
    }

    /// The admin card titled `title` under `tab`.
    static func card(_ title: String, of tab: RoomSettingsTabController) -> NSView? {
        tab.appendix.first { card in
            ([card] + card.descendants(of: NSView.self)).lazy.compactMap { $0 as? SettingsCardView }.first?.accessibilityLabel() == title
        }
    }

    /// The room's power levels as Bob's nio client reads them.
    static func powerLevels(of room: RoomId, as reader: CapabilityCounterpart) async throws -> [String: Any] {
        let path = "/_matrix/client/v3/rooms/\(room.rawValue.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")/state/m.room.power_levels"
        let answer = try await reader.request(.get, path).requiring(path: path)
        return try #require(try JSONSerialization.jsonObject(with: Data(answer.body.utf8)) as? [String: Any])
    }
}

extension CapabilityApp {
    /// The labels of the admin cards' rows under `tab`.
    func adminRowLabels(of tab: RoomSettingsTabController) -> [String] {
        tab.appendix.flatMap { card in ([card] + card.descendants(of: NSView.self)).compactMap { $0.accessibilityLabel() } }
    }

    /// The admin cards' buttons under `tab`.
    func adminButtons(of tab: RoomSettingsTabController) -> [NSButton] {
        tab.appendix.flatMap { $0.descendants(of: NSButton.self) }
    }

    /// Presses the Edit, Change or Remove of the admin row whose label starts with `label`, once the cards show it.
    func pressAdminLink(inRow label: String, of tab: RoomSettingsTabController) async throws {
        var button: NSButton?
        try await settle("the admin row \(label) with its button") {
            let rows = tab.appendix.flatMap { $0.descendants(of: NSView.self) }.filter { $0.accessibilityLabel()?.hasPrefix(label) == true }
            button = rows.first?.descendants(of: NSButton.self).first
            return button != nil
        }
        guard let button else {
            throw CapabilityFailure.noForm("the admin row \(label)")
        }
        await act { Self.press(button) }
    }

    /// Presses the Edit in the heading of the admin card titled `title`, once the card shows it.
    func pressAdminLink(inCard title: String, of tab: RoomSettingsTabController) async throws {
        var button: NSButton?
        try await settle("the admin card \(title) with its Edit") {
            button = RoomPermissionsCapabilityTests.card(title, of: tab)?.descendants(of: NSButton.self).first
            return button != nil
        }
        guard let button else {
            throw CapabilityFailure.noForm("the admin card \(title)")
        }
        await act { Self.press(button) }
    }

    /// Presses the admin cards' action titled `title`, once the cards show it.
    func pressAdminAction(_ title: String, of tab: RoomSettingsTabController) async throws {
        var button: NSButton?
        try await settle("the admin action \(title)") {
            button = adminButtons(of: tab).first { $0.title == title }
            return button != nil
        }
        guard let button else {
            throw CapabilityFailure.noForm("the admin action \(title)")
        }
        await act { Self.press(button) }
    }
}

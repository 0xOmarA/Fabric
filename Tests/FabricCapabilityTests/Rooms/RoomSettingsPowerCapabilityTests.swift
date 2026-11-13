import AppKit
import FabricAppRole
import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Room Settings' controls follow the room's power levels setting by setting (the owner's rule: never a control the room
/// cannot honour; acceptance defect B11 D1): in Bob's room Alice has the default level, and Bob opens exactly one
/// setting's state event to that level. Alice's Settings tab then offers that setting's control and shows every other
/// setting read-only; when Bob closes it again while her tab is open, its control goes too.
///
/// Breakage (recorded 2026-11-13): the tab deciding from the account alone, as it did before these tests: every setting
/// offers its control once any one is allowed, so the other settings' controls show.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RoomSettingsPowerCapabilityTests {
    /// One setting of the tab: its card's title and its state event.
    struct Setting: Sendable, CustomStringConvertible {
        /// The card's title.
        let card: String
        /// The state event the room's power levels gate.
        let type: String

        /// The card's title.
        var description: String { card }
    }

    /// Every setting the tab offers a control for.
    nonisolated static let settings = [
        Setting(card: "Name", type: "m.room.name"), Setting(card: "Topic", type: "m.room.topic"),
        Setting(card: "Who can join", type: "m.room.join_rules"), Setting(card: "Allow guests", type: "m.room.guest_access"),
        Setting(card: "New members can read", type: "m.room.history_visibility"), Setting(card: "Encryption", type: "m.room.encryption"),
    ]

    /// With only `setting` open to Alice's level, the tab offers its control alone; closed again while the tab is open,
    /// it offers none.
    @Test(arguments: settings)
    func settingsOfferOnlyTheControlsTheRoomAllows(_ setting: Setting) async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            try await Self.setLevel(of: setting.type, to: 0, in: room, by: bob)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)

            // Act
            let tab = try await app.openSettings()
            try await app.settle("\(setting.card)'s control offered") { Self.offering(tab).contains(setting.card) }
            let offeredOpen = Self.offering(tab)
            try await Self.setLevel(of: setting.type, to: 50, in: room, by: bob)
            try await app.settle("\(setting.card)'s control gone") { !Self.offering(tab).contains(setting.card) }

            // Assert
            #expect(offeredOpen == [setting.card], "\(offeredOpen)")
            #expect(Self.offering(tab).isEmpty, "\(Self.offering(tab))")
        }
    }

    /// The titles of the tab's own setting cards that offer a control: an Edit link, an enabled checkbox or Turn on
    /// Encryption….
    static func offering(_ tab: RoomSettingsTabController) -> Set<String> {
        _ = tab.view
        tab.view.layoutSubtreeIfNeeded()
        let cards = tab.view.descendants(of: SettingsCardView.self).filter { card in settings.contains { $0.card == card.accessibilityLabel() } }
        return Set(
            cards.compactMap { card -> String? in
                let controls = card.descendants(of: NSButton.self).filter { button in
                    if let box = button as? DetailsCheckbox {
                        return box.isEnabled
                    }
                    return button.title == "Edit" || button.title == "Turn on encryption…"
                }
                return controls.isEmpty ? nil : card.accessibilityLabel()
            })
    }

    /// Bob sets the level of the state event `type` in `room` to `level`, keeping the rest of the power levels.
    static func setLevel(of type: String, to level: Int, in room: RoomId, by bob: CapabilityCounterpart) async throws {
        let path = "/_matrix/client/v3/rooms/\(room.rawValue.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")/state/m.room.power_levels"
        let answer = try await bob.request(.get, path).requiring(path: path)
        var levels = try #require(try JSONSerialization.jsonObject(with: Data(answer.body.utf8)) as? [String: Any])
        var events = levels["events"] as? [String: Any] ?? [:]
        events[type] = level
        levels["events"] = events
        let data = try JSONSerialization.data(withJSONObject: levels)
        let content = try JSONDocument.parse(data).root.value()
        try await bob.setState("m.room.power_levels", content: content, in: room)
    }
}

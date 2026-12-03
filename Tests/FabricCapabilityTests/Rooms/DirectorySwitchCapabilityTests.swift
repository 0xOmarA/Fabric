import AppKit
@testable import FabricAppRole
import FabricCore
import FabricStrings
import FabricTestHarness
import FabricTestScratchTesting
@testable import FabricUI
import Foundation
import Testing

/// Room Settings' "Visible in the Room Directory" switch through the app as it ships, on tuwunel and on Synapse
/// (`GET` and `PUT /directory/list/room/{roomId}`, `POST /publicRooms`; DESIGN 3.18.4): Alice created a public room
/// listed in her server's directory; her Settings tab shows the switch on, as the server answers; she turns it off and
/// Bob, searching the directory from his own client, no longer finds the room; she turns it on again and he finds it.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct DirectorySwitchCapabilityTests {
    @Test(arguments: HomeserverKind.allCases)
    func theSwitchUnlistsAndListsTheRoomForAnotherPerson(on homeserver: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: homeserver) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let name = scenario.server.ownName("Listed Plans")
            let room = try await scenario.server.createRoom(as: alice, CapabilityRoomSetup(name: name, listed: true, joinRule: .publicRoom))
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let window = try app.window
            await app.act { window.openConversationDetails(tab: .settings) }
            try await app.settle("the directory switch") { Self.box(of: window) != nil }
            let shownFirst = Self.box(of: window)?.isOn
            let foundFirst = try await scenario.server.publicRooms(matching: name, as: bob.account).map(\.room)

            // Act
            await app.act { Self.box(of: window)?.performClick(nil) }
            try await app.settle("the switch off after the server's answer") {
                Self.box(of: window)?.isOn == false && window.details.directory.pending == nil
            }
            let foundOff = try await scenario.server.publicRooms(matching: name, as: bob.account).map(\.room)
            await app.act { Self.box(of: window)?.performClick(nil) }
            try await app.settle("the switch on after the server's answer") {
                Self.box(of: window)?.isOn == true && window.details.directory.pending == nil
            }
            let foundOn = try await scenario.server.publicRooms(matching: name, as: bob.account).map(\.room)

            // Assert
            #expect(shownFirst == true)
            #expect(foundFirst == [room])
            #expect(foundOff.isEmpty, "Bob still finds the room: \(foundOff)")
            #expect(foundOn == [room])
            #expect(window.details.directory.problem == nil)
        }
    }

    /// The directory switch of the open Settings tab.
    static func box(of window: MainWindowController) -> DetailsCheckbox? {
        guard let tab = window.details.sheet?.settings as? RoomSettingsTabController else {
            return nil
        }
        let card = tab.appendix.flatMap { [$0] + descendants(of: $0) }.compactMap { $0 as? SettingsCardView }.first {
            $0.accessibilityLabel() == L10n.roomAdminDirectoryTitle()
        }
        return card.flatMap { descendants(of: $0).compactMap { $0 as? DetailsCheckbox }.first }
    }

    /// Every view under `view`.
    static func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }
}

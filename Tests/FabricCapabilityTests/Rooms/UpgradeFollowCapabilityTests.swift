import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Following a room upgrade both ways through the app as it ships (`room_upgrades.md`; acceptance row B13): the old room
/// leads to the new one (Go to New Room), the new room's details lead back (Go to Earlier Conversation), and the room list
/// shows the new room in the old one's place, whether another member upgraded the room over the API or the user did from
/// Room Settings' Upgrade Conversation….
///
/// Breakage (recorded 2026-11-13): the new room's details without the way back, as before these tests: the app comes to
/// rest before the details offer Go to Earlier Conversation.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct UpgradeFollowCapabilityTests {
    /// Bob upgrades his public room over the API: Alice goes to the new room from the old one's bar, the list shows the new
    /// room and not the old, and the new room's details take her back to the old room, which shows the bar again.
    @Test func upgradeByAnotherMemberIsFollowedBothWays() async throws {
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
            let successor = try await RoomPostingCapabilityTests.upgrade(room, by: bob)
            try await app.settle("Join New Room offered") { RoomPostingCapabilityTests.offers(.joinNewRoom, in: window) }
            let bar = try #require(window.pane.standingBar)
            await app.act { CapabilityApp.press(bar.joinNewRoomButton) }
            try await app.settle("the new room shown") { session.shownRoom?.rawValue == successor }
            let listed = try await Self.listed(in: app)
            try await app.goToEarlierConversation()
            try await app.settle("the old room shown with its bar") {
                session.shownRoom == room && RoomPostingCapabilityTests.offersGoToNewRoom(window)
            }

            // Assert
            #expect(listed.contains(successor))
            #expect(!listed.contains(room.rawValue))
        }
    }

    /// Alice, admin of an older room, upgrades it from Room Settings: the window shows the new room, the list shows it and
    /// not the old, and the new room's details take her back to the old room, whose bar leads to the new one again.
    @Test func upgradeFromRoomSettingsIsFollowedBothWays() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await RoomUpgradeControlCapabilityTests.olderRoom(by: bob, with: alice, adminLevel: 100, scenario: scenario)
            let app = try await scenario.launchApp()
            let session = try await app.signIn(alice)
            try await app.open(room)
            let window = try app.window
            let tab = try await app.openSettings()

            // Act
            try await app.pressAdminAction("Upgrade Conversation…", of: tab)
            try await app.settle("the new room shown") { session.shownRoom != nil && session.shownRoom != room }
            let successor = try #require(session.shownRoom)
            try await app.settle("the list showing the new room and not the old") {
                let ids = session.listModel.content.items.map(\.id)
                return ids.contains(successor) && !ids.contains(room)
            }
            try await app.goToEarlierConversation()
            try await app.settle("the old room shown with its bar") {
                session.shownRoom == room && RoomPostingCapabilityTests.offersGoToNewRoom(window)
            }

            // Assert
            let tombstone = try await bob.stateHistory(in: room).all("m.room.tombstone").last
            #expect(tombstone?.string("replacement_room") == successor.rawValue)
        }
    }

    /// The rooms the list shows once it shows the shown room and no longer an old one it replaced.
    static func listed(in app: CapabilityApp) async throws -> [String] {
        let session = try app.session
        try await app.settle("the list showing the shown room") { session.listModel.content.items.contains { $0.id == session.shownRoom } }
        return session.listModel.content.items.map(\.id.rawValue)
    }
}

extension CapabilityApp {
    /// Opens the shown room's details on About and presses Go to New Room's way back, Go to Earlier Conversation, once
    /// the details offer it.
    func goToEarlierConversation() async throws {
        let window = try window
        await act { window.openConversationDetails(tab: .about) }
        var row: DetailsRowView?
        try await settle("Go to Earlier Conversation in the details") {
            window.details.sheet?.view.layoutSubtreeIfNeeded()
            row = window.details.sheet?.view.descendants(of: DetailsRowView.self).first { $0.accessibilityLabel() == "Go to Earlier Conversation" }
            return row != nil
        }
        guard let row else {
            throw CapabilityFailure.noForm("Go to Earlier Conversation")
        }
        await act { _ = row.accessibilityPerformPress() }
    }
}

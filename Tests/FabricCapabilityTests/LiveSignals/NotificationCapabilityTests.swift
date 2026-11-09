import FabricCore
import FabricNotify
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Notifications and the Dock badge through the app as it ships (PLAN W15.2; trace row CAP-notifications; PN 1.8,
/// 1.11.2 and 1.11.3; DESIGN 3.28): a message from nio that tuwunel counts as a notification for Alice is posted to the
/// Mac's notification center and badges the Dock with its room; reading it in the window clears both, as tuwunel's
/// count clears.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct NotificationCapabilityTests {
    /// Bob sends from nio into a room Alice is not reading: tuwunel counts one notification for her there, the app
    /// posts one notification carrying Bob's words, and the Dock tile's badge reads 1 (one room with activity).
    @Test func notificationAndDockBadgeForAMessageFromNio() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.settle("the app at rest") { true }
            let quietBadge = app.dockBadge() ?? ""

            // Act
            _ = try await bob.sendText("Are you around?", to: room)
            try await app.settle("the notification and the badge") {
                (try? app.deliveredNotifications().isEmpty) == false && app.dockBadge() == "1"
            }
            let notifications = try app.deliveredNotifications()
            let atTuwunel = try await scenario.server.served(room, as: alice)

            // Assert
            #expect(quietBadge.isEmpty)
            #expect(atTuwunel.notifications == 1)
            #expect(notifications.count == 1)
            #expect(notifications.first?.content.body.contains("Are you around?") == true)
            #expect(app.dockBadge() == "1")
        }
    }

    /// The same notification and badge, then Alice opens the room in the window she brought forward: her receipt
    /// clears tuwunel's count, then the badge goes and the notification is taken off the notification center. (Two
    /// waits: the receipt gate's one-second dwell is all one wait may let pass at rest.)
    @Test func readingTheRoomClearsTheNotificationAndTheDockBadge() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            _ = try await bob.sendText("Are you around?", to: room)
            try await app.settle("the notification and the badge") {
                (try? app.deliveredNotifications().isEmpty) == false && app.dockBadge() == "1"
            }

            let before = try await scenario.server.served(room, as: alice)

            // Act
            try await app.open(room)
            try await app.attend()
            try await app.settle("tuwunel's count cleared by Alice's receipt", untilAsync: {
                (try? await scenario.server.served(room, as: alice).notifications) == 0
            })
            try await app.settle("the badge cleared and the notification taken off") {
                app.dockBadge() == "" && (try? app.deliveredNotifications().isEmpty) == true
            }

            // Assert
            #expect(before.notifications == 1)
            #expect(app.dockBadge() == "")
            #expect(try app.deliveredNotifications().isEmpty)
        }
    }
}

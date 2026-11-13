import FabricAppRole
import FabricCore
import FabricNotify
import FabricTestDoubles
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
    @Test(arguments: HomeserverKind.allCases) func notificationAndDockBadgeForAMessageFromNio(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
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

    /// The same notification and badge, then Alice opens the room in the window she brought forward, and the message
    /// stays on screen for the receipt gate's dwell (`AttentionFacts.seenDwell`, the test's to advance): her receipt clears
    /// tuwunel's count, the badge goes and the notification is taken off the notification center.
    @Test(arguments: HomeserverKind.allCases) func readingTheRoomClearsTheNotificationAndTheDockBadge(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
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
            try await app.settle("the window brought forward with Bob's message on screen") { true }
            try await scenario.server.timeline.advance(by: AttentionFacts.seenDwell)
            try await app.settle("tuwunel's count, the badge and the notification cleared by Alice's receipt", untilAsync: {
                (try? await scenario.server.served(room, as: alice).notifications) == 0 && app.dockBadge() == ""
                    && (try? app.deliveredNotifications().isEmpty) == true
            })

            // Assert
            #expect(before.notifications == 1)
            #expect(app.dockBadge() == "")
            #expect(try app.deliveredNotifications().isEmpty)
        }
    }

    /// Alice reads Lunch while Bob writes in Plans from nio: the notification for Plans is posted, and clicking it (the
    /// default click macOS hands the notification center's delegate, decoded as `NotificationResponseDelegate` decodes
    /// it) goes through the composition's response router, which opens Plans in the window.
    @Test(arguments: HomeserverKind.allCases) func clickingTheNotificationOpensItsConversation(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let plans = try await bob.createRoom(named: "Plans", members: [alice])
            let lunch = try await bob.createRoom(named: "Lunch", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(lunch)
            _ = try await bob.sendText("Are you around?", to: plans)
            try await app.settle("the notification for Plans") { (try? app.deliveredNotifications().isEmpty) == false }
            let request = try #require(try app.deliveredNotifications().first)

            // Act
            await app.click(request)
            try await app.settle("Plans opened from the notification") { (try? app.session.shownRoom) == plans }

            // Assert
            #expect(try app.session.shownRoom == plans)
            #expect(request.content.body.contains("Are you around?"))
        }
    }

    /// Bob mentions Alice from nio in Plans: the notification is titled with the room, names Bob as its subtitle, and its
    /// body is his words with the pill as Alice's name, the text the presenter shows.
    @Test(arguments: HomeserverKind.allCases) func mentionNotificationNamesTheSenderAndSaysTheMention(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let aliceName = try await scenario.server.displayName(of: alice.userID, as: bob.account)
            let bobName = try await scenario.server.displayName(of: bob.user, as: alice)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.settle("the app at rest") { true }

            // Act
            _ = try await bob.sendMention(of: alice.userID, named: aliceName, saying: "can you review?", to: room)
            try await app.settle("the mention's notification") { (try? app.deliveredNotifications().isEmpty) == false }

            // Assert
            let content = try #require(try app.deliveredNotifications().first).content
            #expect(TypingCapabilityTests.withoutIsolates(content.title) == "Plans")
            #expect(content.subtitle.map(TypingCapabilityTests.withoutIsolates) == bobName)
            #expect(TypingCapabilityTests.withoutIsolates(content.body) == "\(aliceName) can you review?")
        }
    }

    /// Notifications are off for Fabric (denied, or never asked and the user answers the prompt of the first activation
    /// with Don't Allow): Bob's message posts no notification at all, and the Dock tile still badges the room with
    /// activity. A permission that was denied is not asked for again; one never asked is asked for once.
    @Test(arguments: [PresenterAuthorization.denied, .notDetermined])
    func withoutPermissionNothingIsPostedAndTheDockStillBadges(_ permission: PresenterAuthorization) async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            try app.mac.notifications.setAuthorization(permission)
            let presenter = try #require(app.system.presenter as? RecordingPresenter)
            await presenter.answerRequests(with: .deny)
            _ = try await app.signIn(alice)
            try await app.settle("the app at rest") { true }

            // Act
            _ = try await bob.sendText("Are you around?", to: room)
            try await app.settle("the Dock badge") { app.dockBadge() == "1" }
            let atTuwunel = try await scenario.server.served(room, as: alice)

            // Assert
            #expect(atTuwunel.notifications == 1)
            #expect(try app.deliveredNotifications().isEmpty)
            let center = try app.mac.notifications.state()
            #expect(center.adds.isEmpty)
            #expect(center.authorization == .denied)
            #expect(center.requests == (permission == .notDetermined ? 1 : 0))
            #expect(app.dockBadge() == "1")
        }
    }
}

import FabricAccount
import FabricAppRole
import FabricCore
import FabricNotify
import FabricRuntime
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The composed app is started and ended through the app role's own interface (PLAN W15.2; `AppInterface`), as
/// `AppRole.runInterface` wires it: the first activation AppKit sends at launch reaches the runtime, a notification's
/// response reaches the router through the response delegate, a URL opened with the app reaches the activation queue
/// through the application delegate, and Fabric › Quit asks the quit question before the app quits.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct CapabilityLaunchTests {
    /// The notification permission is still to decide: the activation AppKit sends at launch makes the runtime ask
    /// for it once it starts (PN 1.8.1), with no account and no sign-in to ask at.
    @Test func theLaunchActivationAsksForAPermissionStillToDecide() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let mac = try CapabilityMac()
            try mac.notifications.setAuthorization(.notDetermined)

            // Act
            let app = try await scenario.launchApp(on: mac)
            try await app.settle("the permission asked for after the launch's activation") {
                (try? mac.notifications.listing().authorization) == .authorized
            }
            let asked = try mac.notifications.journal().filter { entry in
                if case .request(let presenter) = entry { presenter == "app" } else { false }
            }

            // Assert
            #expect(asked.count == 1)
        }
    }

    /// Bob's message is posted as a notification while Alice reads another room: a click on it, handed to the response
    /// delegate as the notification center hands it, opens its room; back in the other room, its `x-fabric-open:` URL
    /// opened with the app, handed to the application delegate as AppKit hands it, opens the room again.
    @Test func aNotificationsClickAndItsURLEachOpenItsRoom() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let plans = try await bob.createRoom(named: "Plans", members: [alice])
            let lunch = try await bob.createRoom(named: "Lunch", members: [alice])
            let app = try await scenario.launchApp()
            let session = try await app.signIn(alice)
            try await app.open(lunch)
            _ = try await bob.sendText("Are you around?", to: plans)
            try await app.settle("Bob's notification") { (try? app.deliveredNotifications().isEmpty) == false }
            let request = try #require(try app.deliveredNotifications().first)
            let link = try #require(URL(string: request.activation.text))

            // Act
            let clicked = await app.respond(to: request)
            try await app.settle("the clicked notification's room shown") { session.shownRoom == plans }
            try await app.open(lunch)
            await app.open(urls: [link])
            try await app.settle("the opened URL's room shown") { session.shownRoom == plans }

            // Assert
            #expect(clicked != nil)
            #expect(session.shownRoom == plans)
        }
    }

    /// Alice's notifications would stop once Fabric is closed: Fabric › Quit asks the quit question first, and the app
    /// quits once she answers Quit Anyway, replying to AppKit that it may terminate.
    @Test func quitAsksTheQuitQuestionAndQuitsOnceItIsAnswered() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            let session = try await app.signIn(alice)
            let board = try #require(app.composition.process?.environment.board)
            await board.report(.problem(.sessionEnded), from: .session, account: session.surface.account.key)
            try await app.settle("the account's notifications reported worse") { true }

            // Act
            try await app.quit()

            // Assert
            #expect(try app.window.statistics.quitSheets == 1)
            #expect(app.termination.replies == [true])
            #expect(app.composition.phase == .ended)
        }
    }
}

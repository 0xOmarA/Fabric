import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricNotify
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The window's health banner, its fixes, PN's quit sheet and re-authentication composed in the bundle (ES 1.8.11, PN
/// 1.10.4, ES 1.4.5): the banner follows the process's health board for the shown account, its buttons open the right
/// pane, a quit with a delivery problem asks first, and Sign In Again opens the re-authentication sheet.
@MainActor
@Suite(.serialized, .scratchDirectory, .timeLimit(.minutes(2)))
struct HealthCompositionTests {
    /// A delivery problem the health board reports for the shown account puts its banner above the timeline.
    @Test func deliveryProblemOfTheShownAccountShowsItsBanner() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let board = try #require(open.composition.process?.environment.board)

        // Act
        await board.report(.problem(.sessionEnded), from: .session, account: open.account.key)
        let health = open.session.health
        await open.scene.settle { health.selection == .banner(.delivery(.sessionEnded)) }
        let state = health.model.state
        let banner = open.session.banner
        let view = health.view
        await open.close()

        // Assert
        #expect(state == .banner(.delivery(.sessionEnded)))
        #expect(banner != nil)
        #expect(banner === view)
    }

    /// The agent's registration problem counts as a delivery problem only while background delivery is on.
    @Test func agentThatNeedsApprovalIsADeliveryProblemOnlyWhileBackgroundDeliveryIsOn() {
        // Arrange
        let agent = AgentStatusReading.state(.needsApproval)

        // Act
        let on = AccountHealthBanner.delivery(.healthy, agent: agent, preference: .on)
        let off = AccountHealthBanner.delivery(.healthy, agent: agent, preference: .off)
        let skipped = AccountHealthBanner.delivery(.healthy, agent: .skipped, preference: .on)

        // Assert
        #expect(on == .degraded(.loginItemNeedsApproval))
        #expect(off == .healthy)
        #expect(skipped == .healthy)
    }

    /// The banners' fixes: Fabric's page in System Settings › Notifications through the opener, a Settings pane in the
    /// Settings window.
    @Test func bannerButtonsOpenTheNotificationPageAndTheSettingsPane() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let actions = try #require(open.composition.bannerActions)

        // Act
        actions.perform(.openNotificationPermissionSettings)
        actions.perform(.showSettings(.storage))
        let opened = open.scene.systemSettings.opened
        let pane = open.window.settingsModel.pane
        await open.close()

        // Assert
        #expect(opened == [.notifications(bundleIdentifier: BuildIdentity.bundleIdentifier)])
        #expect(pane == .storage)
        #expect(open.window.settings != nil)
    }

    /// Quitting while an account's notifications are degraded shows the quit sheet; Fix keeps the app running and opens
    /// the fix, Quit Anyway quits.
    @Test func quitWithADeliveryProblemAsksAndFixKeepsTheAppRunning() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let board = try #require(open.composition.process?.environment.board)
        await board.report(.problem(.sessionEnded), from: .session, account: open.account.key)
        let actions = try #require(open.composition.bannerActions)

        // Act
        let fixing = Task { await open.composition.confirmQuit() }
        await open.scene.settle { open.window.quitSheet != nil }
        open.window.quitSheet?.fix()
        let fixed = await fixing.value
        let quitting = Task { await open.composition.confirmQuit() }
        await open.scene.settle { open.window.quitSheet != nil }
        open.window.quitSheet?.quitAnyway()
        let quit = await quitting.value
        let performed = actions.performed
        let sheets = open.window.statistics.quitSheets
        await open.close()

        // Assert
        #expect(fixed == .stay)
        #expect(performed == [.reauthenticate])
        #expect(quit == .quit)
        #expect(sheets == 2)
    }

    /// With every account's notifications on, quitting asks nothing.
    @Test func quitWithHealthyNotificationsAsksNothing() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)

        // Act
        let decision = await open.composition.confirmQuit()
        await open.close()

        // Assert
        #expect(decision == .quit)
        #expect(open.window.statistics.quitSheets == 0)
    }

    /// Sign In Again on a soft-logged-out account opens the re-authentication sheet with the homeserver's methods.
    @Test func signInAgainOpensTheReauthenticationSheetOfASoftLoggedOutAccount() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let transport = open.scene.transport
        transport.answer(.get, "/_matrix/client/versions", status: 200, body: #"{"versions":["v1.11","v1.12"]}"#)
        transport.answer(.get, "/_matrix/client/v1/auth_metadata", status: 404, body: #"{"errcode":"M_UNRECOGNIZED","error":"no"}"#)
        transport.answer(.get, "/_matrix/client/v3/login", status: 200, body: #"{"flows":[{"type":"m.login.password"}]}"#)
        let registry = try #require(open.composition.process?.registry)
        guard case .found(let row) = try await registry.account(open.account.key) else {
            Issue.record("the account has no registry row")
            return
        }
        _ = try await registry.transition(open.account.key, from: row.sequence, to: .softLoggedOut(.serverRequested))
        let actions = try #require(open.composition.bannerActions)

        // Act
        actions.perform(.reauthenticate)
        await open.scene.settle { open.window.form != nil || !open.scene.prompts.informations.isEmpty }
        let kind = open.window.form?.kind
        let informations = open.scene.prompts.informations
        await open.close()

        // Assert
        guard case .reauthentication(let model) = kind else {
            Issue.record("the re-authentication sheet was not shown: \(informations.joined(separator: " | "))")
            return
        }
        #expect(model.options.password)
        #expect(open.window.statistics.reauthenticationSheets == 1)
    }
}

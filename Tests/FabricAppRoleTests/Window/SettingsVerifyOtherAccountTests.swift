import AppKit
import FabricAccount
import FabricAppRole
import FabricCore
import FabricE2EE
import FabricPresentation
import FabricTestScratchTesting
import FabricUI
import Testing

/// Settings' Verify This Mac… for an account the main window does not show (third audit SE3): the request goes to that
/// account's other devices, so its comparison sheet must come up on this Mac too. The window shows that account first, as
/// following a link to it does, and the flow's sheet comes up in front; a request that only arrives from another device
/// still waits until its account is shown.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SettingsVerifyOtherAccountTests {
    /// Two accounts, the window on the first; Settings › Privacy & Security of the second; Verify This Mac… there. The
    /// window then shows the second account with the flow's sheet, and the first account's window showed none.
    @Test func verifyThisMacForAnAccountTheWindowDoesNotShowShowsItsSheet() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            let second = try await scene.signInSecondAccount()
            try await scene.installCrossSignedOwnDevice(account: second.key, thisMac: .unverified)
        }
        let first = open.account.key
        let second = AppScene.secondAccount
        open.window.openSettings(.privacyAndSecurity, account: AppScene.secondAccount)
        let panes = try #require(open.window.settings?.panes)
        let models = try await AccountUIScopeCompositionTests.models(of: second, in: panes, open: open)
        let shownBefore = open.window.session?.surface.key
        let sheetBefore = open.window.verificationSheet.model

        // Act
        let actions = models.session.settings.securityActions
        await open.scene.settled { actions.begin(.startVerification(.ownDevices)) }
        await open.scene.settle {
            if case .finished = actions.state { true } else { false }
        }
        let ended = actions.state
        await open.scene.settle { open.window.verificationSheet.model != nil }
        let shownAfter = open.window.session?.surface.key
        let sheet = open.window.verificationSheet.model
        let sessionsOfSheet = models.session.verifications.shown
        await open.close()

        // Assert
        #expect(shownBefore == first)
        #expect(sheetBefore == nil)
        guard case .finished(_, .completed(.verificationStarted)) = ended else {
            Issue.record("the verification did not start: \(ended)")
            return
        }
        #expect(shownAfter == second)
        #expect(sheet != nil)
        #expect(sheet === sessionsOfSheet)
    }
}

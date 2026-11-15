import AppKit
import FabricStrings
import FabricUI
import Testing

/// Keep Your Messages Safe while Set Up Recovery waits for this Mac's new encryption keys, which right after a new
/// account's sign-in are still being published (`SecurityGateway` waits for them): the page says what it waits for, not
/// only that it is busy, and goes back to "Making your recovery key…" once the keys are there.
@MainActor
struct FirstRunWaitsForKeysTests {
    /// Set Up Recovery pressed on a new account: while the keys are awaited the page's status names them; once they are
    /// there it names the key being made.
    @Test func theMakingKeyPageNamesTheKeysItWaitsFor() {
        // Arrange
        let plan = FirstRunPlan(user: "@noor:example.org", hasIdentityWithOtherDevices: false, hasRecovery: false)
        let controller = FirstRunController(plan: plan, appIcon: nil, options: .fixed(.standard))
        controller.perform(.makeRecoveryKey)

        // Act
        controller.setUpWaitsForKeys(true)
        let waiting = controller.page
        controller.setUpWaitsForKeys(false)
        let making = controller.page

        // Assert
        #expect(waiting.parts == [.notice(.status(L10n.firstRunWaitingForKeys()))])
        #expect(waiting.isBusy)
        #expect(making.parts == [.notice(.status(L10n.firstRunMakingKey()))])
    }
}

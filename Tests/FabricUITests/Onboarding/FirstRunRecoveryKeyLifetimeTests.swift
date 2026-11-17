import AppKit
import FabricUI
import Testing

/// The recovery key's words live in first run only while Keep Your Messages Safe shows them: once the person moves on
/// (I Saved It, Later) or the pages close, the controller holds them no longer.
@MainActor
struct FirstRunRecoveryKeyLifetimeTests {
    /// A made key that was saved: the controller held it while its page showed it, and holds it no longer once the next
    /// page shows.
    @Test func theKeyIsDroppedOnceItsPageIsLeft() {
        // Arrange
        let plan = FirstRunPlan(user: "@noor:example.org", hasIdentityWithOtherDevices: false, hasRecovery: false)
        let controller = FirstRunController(plan: plan, appIcon: nil, options: .fixed(.standard))
        controller.perform(.makeRecoveryKey)
        controller.recoveryKeyMade("EsTc 1234 abcd EFGH 5678 ijkl MNOP 9012 qrst UVWX 3456 yzab")
        let whileShown = controller.holdsRecoveryKey

        // Act
        controller.perform(.keyWasSaved)
        let afterwards = controller.holdsRecoveryKey

        // Assert
        #expect(whileShown)
        #expect(!afterwards)
        #expect(controller.step != .keepSafe)
    }

    /// The pages close while the key shows (the account left, or Done elsewhere): `forgetSecrets()` drops it.
    @Test func closingThePagesDropsTheKey() {
        // Arrange
        let plan = FirstRunPlan(user: "@noor:example.org", hasIdentityWithOtherDevices: false, hasRecovery: false)
        let controller = FirstRunController(plan: plan, appIcon: nil, options: .fixed(.standard))
        controller.perform(.makeRecoveryKey)
        controller.recoveryKeyMade("EsTc 1234 abcd EFGH 5678 ijkl MNOP 9012 qrst UVWX 3456 yzab")

        // Act
        controller.forgetSecrets()

        // Assert
        #expect(!controller.holdsRecoveryKey)
    }
}

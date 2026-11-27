import AppKit
import FabricUI
import Testing

/// The recovery key's words live in first run only while Keep Your Messages Safe shows them: once the person moves on
/// (I Saved It, Later) or the pages close, the controller holds them no longer.
@MainActor
struct FirstRunRecoveryKeyLifetimeTests {
    /// A failed record keeps the same key and answer available for a retry, and a success clears both.
    @Test func savedKeyConfirmationWaitsForTheAccountAndCanRetry() throws {
        // Arrange
        let plan = FirstRunPlan(user: "@noor:example.org", hasIdentityWithOtherDevices: false, hasRecovery: false)
        let controller = FirstRunController(plan: plan, appIcon: nil, options: .fixed(.standard))
        let handler = RecordingFirstRun()
        controller.handler = handler
        controller.perform(.makeRecoveryKey)
        controller.recoveryKeyMade("EsTc 1234 abcd EFGH 5678 ijkl MNOP 9012 qrst UVWX 3456 yzab")
        controller.pageView.onEdit(.lastGroup, "yzab")
        let confirmationField = try #require(controller.pageView.field(.lastGroup))

        // Act
        controller.perform(.keyWasSaved)
        controller.perform(.keyWasSaved)
        let pending = (controller.step, controller.holdsRecoveryKey, controller.page.footer.trailing?.isEnabled)
        controller.recoveryKeyConfirmationRefused("Recording failed.")
        let retry = (controller.step, controller.holdsRecoveryKey, controller.page.footer.trailing?.isEnabled, controller.page.notice)
        controller.perform(.keyWasSaved)
        controller.recoveryKeyConfirmationSucceeded()

        // Assert
        #expect(pending.0 == .keepSafe && pending.1 && pending.2 == false)
        #expect(retry.0 == .keepSafe && retry.1 && retry.2 == true && retry.3 == .weather("Recording failed.", []))
        #expect(handler.calls == ["makeRecoveryKey", "recoveryKeySaved", "recoveryKeySaved"])
        #expect(controller.step == .notify && !controller.holdsRecoveryKey)
        #expect(confirmationField.stringValue.isEmpty)
    }

    /// A whole group that is not the key's last says so under the field, as Settings does (C-236); a shorter entry says
    /// nothing yet, and the right group clears it and lets Continue go on.
    @Test func aWrongLastGroupIsSaid() throws {
        // Arrange
        let plan = FirstRunPlan(user: "@noor:example.org", hasIdentityWithOtherDevices: false, hasRecovery: false)
        let controller = FirstRunController(plan: plan, appIcon: nil, options: .fixed(.standard))
        let handler = RecordingFirstRun()
        controller.handler = handler
        controller.perform(.makeRecoveryKey)
        controller.recoveryKeyMade("EsTc 1234 abcd EFGH 5678 ijkl MNOP 9012 qrst UVWX 3456 yzab")

        // Act
        controller.pageView.onEdit(.lastGroup, "zz")
        let partial = (controller.page.notice, controller.page.footer.trailing?.isEnabled)
        controller.pageView.onEdit(.lastGroup, "zzzz")
        let wrong = (controller.page.notice, controller.page.footer.trailing?.isEnabled)
        controller.pageView.onEdit(.lastGroup, "yzab")
        let right = (controller.page.notice, controller.page.footer.trailing?.isEnabled)

        // Assert
        #expect(partial.0 == nil && partial.1 == false)
        #expect(wrong.0 == .refusal(SecurityCopy.recoveryKeyGroupWrong) && wrong.1 == false)
        #expect(right.0 == nil && right.1 == true)
        #expect(handler.calls == ["makeRecoveryKey"])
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

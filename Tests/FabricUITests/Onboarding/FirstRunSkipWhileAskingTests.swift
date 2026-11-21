import AppKit
import FabricUI
import Testing

/// Skip on Verify This Mac while Use Another Device's request is still being sent (before any flow is on screen) tells
/// the app, which withdraws the request at the other devices once it exists; a Skip while nothing is asked tells it
/// nothing.
@MainActor
struct FirstRunSkipWhileAskingTests {
    /// Use Another Device, then Skip before the flow's sheet shows: the handler hears the skip while asking, once, and
    /// the page moves on; a Skip on a page that asked for nothing is an ordinary skip.
    @Test func skipWhileTheRequestIsSentIsReportedOnce() {
        // Arrange
        let plan = FirstRunPlan(user: "@noor:example.org", hasIdentityWithOtherDevices: true, hasRecovery: true)
        let asking = FirstRunController(plan: plan, appIcon: nil, options: .fixed(.standard))
        let idle = FirstRunController(plan: plan, appIcon: nil, options: .fixed(.standard))
        let askingHandler = RecordingFirstRun()
        let idleHandler = RecordingFirstRun()
        asking.handler = askingHandler
        idle.handler = idleHandler
        asking.perform(.verifyWithAnotherDevice)

        // Act
        asking.perform(.skipStep)
        idle.perform(.skipStep)

        // Assert
        #expect(askingHandler.calls == ["verifyWithAnotherDevice", "skippedWhileAsking"])
        #expect(asking.step != .verify)
        #expect(idleHandler.calls.isEmpty)
        #expect(idle.step != .verify)
    }

    /// A failed overview keeps Get Notified available, with one read in flight and no jump after the user moves on.
    @Test func failedSecurityOverviewCanRetryWithoutBlockingIndependentSteps() {
        // Arrange
        let notifications = FirstRunPlan(
            user: "@noor:example.org", hasIdentityWithOtherDevices: false, hasRecovery: false, canSetUpRecovery: false)
        let recovered = FirstRunPlan(user: notifications.user, hasIdentityWithOtherDevices: true, hasRecovery: false)
        let controller = FirstRunController(plan: notifications, appIcon: nil, options: .fixed(.standard))
        let handler = RecordingFirstRun()
        controller.handler = handler

        // Act
        controller.securityOverviewFailed()
        let failed = controller.page
        controller.perform(.tryAgain)
        controller.perform(.tryAgain)
        let pending = controller.page
        controller.perform(.skipStep)
        controller.securityOverviewResolved(recovered)

        // Assert
        #expect(failed.footer.trailing?.action == .turnOnNotifications)
        #expect(failed.notice == .weather(
            SetupCopy.firstRunSecurityReadFailed, [SetupLink(SetupCopy.tryAgain, action: .tryAgain)]))
        #expect(pending.notice == .status(SetupCopy.firstRunSecurityReading))
        #expect(handler.calls == ["retrySecurityOverview"])
        #expect(controller.step == .loginItems && controller.page.notice == nil)
    }
}

/// A first-run handler that records which of its calls came, in order (also `RecoveryEntryTests`).
@MainActor
final class RecordingFirstRun: FirstRunHandling {
    /// The calls, by name.
    private(set) var calls: [String] = []

    /// Records Use Another Device.
    func verifyWithAnotherDevice() { calls.append("verifyWithAnotherDevice") }
    /// Records a skip while asking.
    func skippedWhileAsking() { calls.append("skippedWhileAsking") }
    /// Records a retry of the first overview.
    func retrySecurityOverview() { calls.append("retrySecurityOverview") }
    /// Records the recovery key's Continue.
    func enterRecovery(_ typed: String) { calls.append("enterRecovery") }
    /// Records Set Up Recovery.
    func makeRecoveryKey() { calls.append("makeRecoveryKey") }
    /// Records Copy.
    func copy(_ key: String) { calls.append("copy") }
    /// Records Save to File….
    func save(_ key: String) { calls.append("save") }
    /// Records the key page's Continue.
    func recoveryKeySaved(_ key: String) { calls.append("recoveryKeySaved") }
    /// Records Turn On Notifications.
    func turnOnNotifications() { calls.append("turnOnNotifications") }
    /// Records the background item's Continue.
    func allowBackgroundItem() { calls.append("allowBackgroundItem") }
    /// Records Done.
    func finished() { calls.append("finished") }
}

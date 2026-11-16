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

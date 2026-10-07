import FabricAPI
import FabricNotify
import FabricRuntime
import Synchronization
import Testing

@testable import FabricUI

/// A notification controller that answers as scripted and records every change.
final class ScriptedNotificationController: NotificationSettingsControlling, Sendable {
    /// What every change answers; it may wait at a gate.
    private let answer: @Sendable () async -> NotificationSettingsOutcome
    /// The changes so far.
    private let log = Mutex<[NotificationSettingsChange]>([])

    /// A controller answering with `answer`.
    init(_ answer: @escaping @Sendable () async -> NotificationSettingsOutcome) {
        self.answer = answer
    }

    /// The changes applied so far.
    var changes: [NotificationSettingsChange] {
        log.withLock { $0 }
    }

    /// Returns once `count` changes arrived.
    func waitForChanges(_ count: Int) async {
        while changes.count < count {
            await Task.yield()
        }
    }

    /// Records the change and answers.
    func apply(_ change: NotificationSettingsChange) async -> NotificationSettingsOutcome {
        log.withLock { $0.append(change) }
        return await answer()
    }
}

/// `NotificationSettingsModel` and the sentences of the notification pane.
@MainActor
struct NotificationSettingsModelTests {
    /// A snapshot of a healthy account.
    private static let snapshot = NotificationSettingsSnapshot(
        effective: .on, deviceDelivery: .on, privacy: .full, receipts: .publicReceipt, background: .on, agent: .running,
        groupRooms: .everyMessage, directChats: .on, calls: .on, invites: .on, keywords: ["fabric"], everythingOff: false)

    /// A pane over `controller`.
    private static func model(_ controller: ScriptedNotificationController, clock: ManualTestClock = ManualTestClock()) -> NotificationSettingsModel {
        NotificationSettingsModel(snapshot: snapshot, controller: controller, clock: clock)
    }

    /// An applied change clears its wait and leaves no notice; the pane still shows the snapshot read back.
    @Test(.timeLimit(.minutes(1))) func appliedChangeClearsItsWaitAndLeavesTheSnapshotToTheReadBack() async {
        // Arrange
        let controller = ScriptedNotificationController { .applied }
        let model = Self.model(controller)

        // Act
        model.apply(.backgroundDelivery(.off))
        let state = await awaitState(of: model) { $0.pending == nil && controller.changes.count == 1 }

        // Assert
        #expect(controller.changes == [.backgroundDelivery(.off)])
        #expect(state == NotificationSettingsState(snapshot: Self.snapshot, pending: nil, notice: nil))
    }

    /// A refused change names the change and the reason, and the controls come back.
    @Test(.timeLimit(.minutes(1))) func refusedChangeNamesTheChangeAndTheReason() async {
        // Arrange
        let controller = ScriptedNotificationController { .failed(.registration(.failed(code: 1))) }
        let model = Self.model(controller)

        // Act
        model.apply(.backgroundDelivery(.on))
        let state = await awaitState(of: model) { $0.notice != nil }

        // Assert
        #expect(state.notice == .failed(.backgroundDelivery(.on), .registration(.failed(code: 1))))
        #expect(state.pending == nil)
    }

    /// A change nobody answers ends as timed out at the limit, and its late answer changes nothing.
    @Test(.timeLimit(.minutes(1))) func silentChangeTimesOutAndItsLateAnswerIsDiscarded() async {
        // Arrange
        let release = Gate()
        let clock = ManualTestClock()
        let controller = ScriptedNotificationController {
            await release.wait()
            return .applied
        }
        let model = Self.model(controller, clock: clock)
        model.apply(.rule(.calls(.off)))
        await controller.waitForChanges(1)
        while clock.sleeperCount == 0 {
            await Task.yield()
        }

        // Act
        clock.advance(by: NotificationSettingsModel.limit)
        let timedOut = await awaitState(of: model) { $0.notice != nil }
        await release.open()
        while model.discardedResults < 1 {
            await Task.yield()
        }

        // Assert
        #expect(timedOut.notice == .timedOut(.rule(.calls(.off))))
        #expect(model.state == timedOut)
    }

    /// A second change while one is in flight is ignored.
    @Test(.timeLimit(.minutes(1))) func secondChangeWhileOneIsInFlightIsIgnored() async {
        // Arrange
        let release = Gate()
        let controller = ScriptedNotificationController {
            await release.wait()
            return .applied
        }
        let model = Self.model(controller)
        model.apply(.deviceDelivery(.off))
        await controller.waitForChanges(1)

        // Act
        model.apply(.privacy(.hidden))
        await release.open()
        _ = await awaitState(of: model) { $0.pending == nil }

        // Assert
        #expect(controller.changes == [.deviceDelivery(.off)])
    }

    /// A newer snapshot replaces what the pane shows without touching the change in flight.
    @Test(.timeLimit(.minutes(1))) func newerSnapshotReplacesWhatIsShown() async {
        // Arrange
        let release = Gate()
        let controller = ScriptedNotificationController {
            await release.wait()
            return .applied
        }
        let model = Self.model(controller)
        model.apply(.deviceDelivery(.off))
        await controller.waitForChanges(1)
        let changed = NotificationSettingsSnapshot(
            effective: .off(.deviceDeliveryOff), deviceDelivery: .off, privacy: .full, receipts: .publicReceipt, background: .on, agent: .running,
            groupRooms: .everyMessage, directChats: .on, calls: .on, invites: .on, keywords: ["fabric"], everythingOff: false)

        // Act
        model.update(changed)
        let whileInFlight = model.state
        await release.open()
        _ = await awaitState(of: model) { $0.pending == nil }

        // Assert
        #expect(whileInFlight == NotificationSettingsState(snapshot: changed, pending: .deviceDelivery(.off), notice: nil))
        #expect(model.state == NotificationSettingsState(snapshot: changed, pending: nil, notice: nil))
    }

    /// The status line follows the preference first, then the registrar's progress, then the agent's availability.
    @Test func statusLineFollowsPreferenceThenProgressThenAvailability() {
        // Arrange
        let problem = DeliveryProblem.loginItemNeedsApproval

        // Act
        let lines = [
            AgentStatusLine(preference: .off, registering: true, availability: .available),
            AgentStatusLine(preference: .on, registering: true, availability: .unavailable(problem)),
            AgentStatusLine(preference: .on, registering: false, availability: .available),
            AgentStatusLine(preference: .on, registering: false, availability: .unavailable(problem)),
        ]

        // Assert
        #expect(lines == [.off, .waitingForHelper, .running, .unavailable(problem)])
    }

    /// Every state of the account's notifications has its own sentence, and a failed login-items fix is named.
    @Test func everyEffectiveStateAndFailureHasItsOwnSentence() {
        // Arrange
        let states: [EffectiveNotificationState] = [
            .on, .onlyWhileOpen(.agentNotRunning(.noLiveAgent)), .off(.masterRule), .off(.deviceDeliveryOff), .off(.backgroundDeliveryOff),
            .degraded(.sessionEnded),
        ]
        let notices: [NotificationSettingsNotice] = [
            .timedOut(.privacy(.hidden)), .failed(.privacy(.hidden), .connection(.offline)), .failed(.privacy(.hidden), .storage),
            .failed(.backgroundDelivery(.on), .registration(.failed(code: 1))), .failed(.deviceDelivery(.on), .registration(.failed(code: 1))),
        ]

        // Act
        let stateSentences = states.map { NotificationCopy.state($0) }
        let noticeSentences = notices.map { NotificationCopy.notice($0) }

        // Assert
        #expect(Set(stateSentences).count == states.count)
        #expect(Set(noticeSentences).count == notices.count)
        #expect(noticeSentences[3].contains("Login Items"))
    }
}

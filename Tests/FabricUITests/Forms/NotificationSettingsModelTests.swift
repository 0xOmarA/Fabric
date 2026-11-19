import FabricAPI
import FabricAccount
import FabricCore
import FabricNotify
import FabricPresentation
import FabricRuntime
import Synchronization
import FabricTestTime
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

    /// Records the change and answers.
    func apply(_ change: NotificationSettingsChange) async -> NotificationSettingsOutcome {
        log.withLock { $0.append(change) }
        return await answer()
    }
}

/// Answers given one after another.
private final class NotificationOutcomeQueue: Sendable {
    /// The answers left; the last one repeats.
    private let answers: Mutex<[NotificationSettingsOutcome]>

    /// A queue of `answers`.
    init(_ answers: [NotificationSettingsOutcome]) {
        self.answers = Mutex(answers)
    }

    /// The next answer.
    func next() -> NotificationSettingsOutcome {
        answers.withLock { $0.count > 1 ? $0.removeFirst() : $0.first ?? .applied }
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
    private static func model(_ controller: ScriptedNotificationController, time: ManualTimeSource = ManualTimeSource()) -> NotificationSettingsModel {
        NotificationSettingsModel(snapshot: snapshot, controller: controller, time: time.timeSource)
    }

    /// An applied change clears its wait and leaves no notice; the pane still shows the snapshot read back.
    @Test func appliedChangeClearsItsWaitAndLeavesTheSnapshotToTheReadBack() async {
        // Arrange
        let controller = ScriptedNotificationController { .applied }
        let model = Self.model(controller)

        // Act
        model.apply(.backgroundDelivery(.off))
        await model.settled()
        let state = model.state

        // Assert
        #expect(controller.changes == [.backgroundDelivery(.off)])
        #expect(state == NotificationSettingsState(snapshot: Self.snapshot, pending: nil, notice: nil))
    }

    /// A refused change names the change and the reason, and the controls come back.
    @Test func refusedChangeNamesTheChangeAndTheReason() async {
        // Arrange
        let controller = ScriptedNotificationController { .failed(.registration(.failed(code: 1))) }
        let model = Self.model(controller)

        // Act
        model.apply(.backgroundDelivery(.on))
        await model.settled()
        let state = model.state

        // Assert
        #expect(state.notice == .failed(.backgroundDelivery(.on), .registration(.failed(code: 1))))
        #expect(state.pending == nil)
    }

    /// Each change's notice is said at its own row, and only a change the pane draws no row of, or an action the account
    /// is not offered, under the pane (third audit NO2).
    @Test func eachChangesNoticeIsSaidAtItsOwnRow() throws {
        // Arrange
        let room = try RoomId("!plans:example.org")
        let changes: [NotificationSettingsChange] = [
            .backgroundDelivery(.on), .deviceDelivery(.off), .privacy(.hidden), .receipts(.privateReceipt), .rule(.room(room, .mute)),
            .rule(.groupRooms(.everyMessage)), .rule(.directChats(.off)), .rule(.calls(.off)), .rule(.invites(.off)), .rule(.addKeyword("deploy")),
            .rule(.removeKeyword("deploy")), .rule(.disableEverythingOff),
        ]

        // Act
        let places = changes.map { NotificationSettingsNotice.failed($0, .storage).place }
        let timedOut = NotificationSettingsNotice.timedOut(.rule(.calls(.off))).place
        let guest = NotificationSettingsNotice.needsFullAccount(.pushRules).place

        // Assert
        #expect(
            places == [
                .backgroundDelivery, .deviceDelivery, .privacy, .pane, .room(room), .groupRooms, .directChats, .calls, .invites, .keywords, .keywords,
                .everythingOff,
            ])
        #expect(timedOut == .calls)
        #expect(guest == .pane)
    }

    /// Try Again applies the failed change again and clears the notice once it is taken; a notice about an action the
    /// account is not offered has nothing to try again.
    @Test func tryAgainAppliesTheFailedChangeAgain() async {
        // Arrange
        let answers = NotificationOutcomeQueue([.failed(.connection(.refused(.forbidden))), .applied])
        let controller = ScriptedNotificationController { answers.next() }
        let model = Self.model(controller)
        model.apply(.rule(.directChats(.off)))
        await model.settled()
        let failed = model.state.notice

        // Act
        model.tryAgain()
        await model.settled()

        // Assert
        #expect(failed == .failed(.rule(.directChats(.off)), .connection(.refused(.forbidden))))
        #expect(controller.changes == [.rule(.directChats(.off)), .rule(.directChats(.off))])
        #expect(model.state.notice == nil)
        #expect(NotificationSettingsNotice.needsFullAccount(.pushRules).retried == nil)
    }

    /// A change nobody answers ends as timed out at the limit, and its late answer changes nothing.
    @Test func silentChangeTimesOutAndItsLateAnswerIsDiscarded() async {
        // Arrange
        let release = Gate()
        let time = ManualTimeSource()
        let controller = ScriptedNotificationController {
            await release.wait()
            return .applied
        }
        let model = Self.model(controller, time: time)
        model.apply(.rule(.calls(.off)))
        await model.awaitHeld(at: release)
        await time.settle()

        // Act
        await time.advance(by: NotificationSettingsModel.limit - .seconds(1))
        let beforeLimit = model.state
        await time.advance(by: .seconds(1))
        let timedOut = model.state
        release.open()
        await model.settled()

        // Assert
        #expect(beforeLimit.notice == nil)
        #expect(beforeLimit.pending == .rule(.calls(.off)))
        #expect(timedOut.notice == .timedOut(.rule(.calls(.off))))
        #expect(model.state == timedOut)
        #expect(model.discardedResults == 1)
        #expect(time.sleeperCount == 0)
    }

    /// A second change while one is in flight is ignored.
    @Test func secondChangeWhileOneIsInFlightIsIgnored() async {
        // Arrange
        let release = Gate()
        let controller = ScriptedNotificationController {
            await release.wait()
            return .applied
        }
        let model = Self.model(controller)
        model.apply(.deviceDelivery(.off))
        await model.awaitHeld(at: release)

        // Act
        model.apply(.privacy(.hidden))
        release.open()
        await model.settled()

        // Assert
        #expect(controller.changes == [.deviceDelivery(.off)])
        #expect(model.state.pending == nil)
    }

    /// A newer snapshot replaces what the pane shows without touching the change in flight.
    @Test func newerSnapshotReplacesWhatIsShown() async {
        // Arrange
        let release = Gate()
        let controller = ScriptedNotificationController {
            await release.wait()
            return .applied
        }
        let model = Self.model(controller)
        model.apply(.deviceDelivery(.off))
        await model.awaitHeld(at: release)
        let changed = NotificationSettingsSnapshot(
            effective: .off(.deviceDeliveryOff), deviceDelivery: .off, privacy: .full, receipts: .publicReceipt, background: .on, agent: .running,
            groupRooms: .everyMessage, directChats: .on, calls: .on, invites: .on, keywords: ["fabric"], everythingOff: false)

        // Act
        model.update(changed)
        let whileInFlight = model.state
        release.open()
        await model.settled()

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

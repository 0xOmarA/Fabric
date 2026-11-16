internal import FabricAPI
package import FabricCore
internal import os

/// The lease-scoped proactive refresh of one owned account (EI 1.10; attacks R1-B11, R1-P12,
/// R2-PERFORMANCE-06).
///
/// The schedule is persisted (`credentials.refresh_due_at`), so whichever process owns the account acts on
/// it, whichever process received the token. The timer compares this process's estimate of the homeserver
/// clock with the due instant and refreshes once the estimate passes it, at a quiet moment: never before the
/// first sync segment of the lease or of a wake has committed, never within 5 s of a path change, and never
/// between `willSleep` and the next wake. It sleeps on the continuous clock until the due instant and
/// re-evaluates at every moment it is told about and at every schedule change; nothing local is persisted
/// (Law 14). With tuwunel's default 7-day lifetime that is one refresh every 3.5 days.
///
/// A token the estimate shows already expired is refreshed at once, without waiting for a sync segment: a
/// request with it is certain to be rejected (the owner's `prepareForRequests()` covers the first request of a
/// lease and of a wake; the timer covers a token that expires while the owner waits).
///
/// What the timer does is `decide(_:now:phase:)`, a pure function of its inputs; the loop only feeds it and acts on
/// the answer. Every wait is a tracked wait on the injected clock (backbone 3.7), and `waitUntilParked(_:)` tells a
/// caller that the loop has decided and gone back to waiting, so "nothing was refreshed" is read after the decision.
///
/// ```swift
/// let timer = ProactiveRefreshTimer(refresher: refresher, time: time)
/// group.addTask("refreshTimer") { await timer.run(moments) }   // moments fed by the runtime until the lease ends
/// ```
package actor ProactiveRefreshTimer {
    /// How long after a path change a proactive refresh waits.
    package static let pathQuietTime: Duration = .seconds(5)

    /// The owner's refresher.
    private let target: any RefreshTarget
    /// The continuous clock the timer sleeps on.
    private let clock: OpenedClock
    /// The activity the timer's tasks are counted in.
    private let activity: Activity
    /// Wakes the loop when a moment or a schedule change arrives.
    private let signal = WakeSignal()
    /// Notified each time the loop goes back to waiting, for `waitUntilParked(_:)`.
    private let parkings = WakeSignal()
    /// What the next decision is made from.
    private var inputs = RefreshTimerInputs.atAcquisition
    /// How many moments the timer has taken into account, so a caller that sent one can wait until it applies
    /// before it moves time (diagnostics and tests, like the coordinator's network follow progress).
    package private(set) var momentsNoted = 0
    /// How many times the loop has decided to wait and gone back to waiting.
    package private(set) var parkCount = 0

    /// A timer over `refresher`, sleeping on `time.continuous`. It starts at acquisition, so the first segment
    /// of the lease has not committed yet.
    package init(refresher: any RefreshTarget, time: TimeSource) {
        target = refresher
        clock = .continuous(of: time)
        activity = time.activity
    }

    /// Runs until `moments` ends (the lease ends) or the calling task is cancelled.
    package func run(_ moments: some AsyncSequence<RefreshMoment, Never> & Sendable) async {
        let schedules = target.scheduleChanges()
        await withTrackedTaskGroup(in: activity, of: Void.self) { group in
            group.addTask("refreshTimer.moments") {
                for await moment in moments {
                    await self.note(moment)
                }
            }
            group.addTask("refreshTimer.schedules") {
                for await _ in schedules {
                    await self.scheduleChanged()
                }
            }
            group.addTask("refreshTimer.loop") {
                await self.loop()
            }
            _ = await group.next()
            group.cancelAll()
        }
    }

    /// Returns once the loop has gone back to waiting at least `count` times since the timer was made, or when the
    /// calling task is cancelled first. Each return to waiting follows a decision, so a caller that fed a moment and
    /// waits for the next parking reads the refresher only after the timer acted on that moment.
    package func waitUntilParked(_ count: Int) async {
        while parkCount < count, !Task.isCancelled {
            let generation = parkings.generation
            await parkings.wait(since: generation)
        }
    }

    /// What the timer does, given what it knows: pure, so every combination of inputs is checked without a loop.
    ///
    /// Asleep, it waits for the next moment. A pause after a transient failure holds until its end, or until the next
    /// moment when the failure named no retry delay. Otherwise the token's phase decides: an unscheduled token waits, a
    /// token not yet due waits until its due instant, an expired one is refreshed at once, and a due one is refreshed
    /// once the first segment has committed and at least `pathQuietTime` has passed since the last path change.
    package static func decide(_ inputs: RefreshTimerInputs, now: ClockReading, phase: TokenPhase) -> RefreshTimerDecision {
        guard case .awake = inputs.power else {
            return .waitForChange
        }
        switch inputs.pause {
        case .none: break
        case .until(let end, _) where now < end: return .waitUntil(end)
        case .until: break
        case .untilNextMoment: return .waitForChange
        }
        switch phase {
        case .unscheduled:
            return .waitForChange
        case .notYetDue(let remaining):
            return .waitUntil(now.advanced(by: remaining))
        case .expired:
            return .refreshNow
        case .due:
            guard case .committed = inputs.segment else {
                return .waitForChange
            }
            if case .changed(let at) = inputs.path, now < at.advanced(by: pathQuietTime) {
                return .waitUntil(at.advanced(by: pathQuietTime))
            }
            return .refreshNow
        }
    }

    /// Takes a moment into account and re-evaluates.
    private func note(_ moment: RefreshMoment) {
        switch moment {
        case .firstSegmentCommitted:
            inputs.segment = .committed
        case .pathChanged:
            inputs.path = .changed(at: clock.now)
        case .willSleep:
            inputs.power = .asleep
        case .didWake:
            inputs.power = .awake
            inputs.segment = .awaitingFirstSegment
            inputs.pause = .none
        }
        momentsNoted += 1
        signal.notify()
    }

    /// A new pair was committed: its schedule replaces the old one and any pause ends.
    private func scheduleChanged() {
        inputs.pause = .none
        signal.notify()
    }

    /// Decides, refreshes or waits, until cancelled.
    private func loop() async {
        while !Task.isCancelled {
            let generation = signal.generation
            let phase = await target.phase()
            switch Self.decide(inputs, now: clock.now, phase: phase) {
            case .refreshNow:
                await refreshNow()
            case .waitUntil(let deadline):
                await waitForChange(since: generation, until: deadline)
            case .waitForChange:
                await waitForChange(since: generation, until: nil)
            }
        }
    }

    /// Refreshes and, on a transient failure, pauses under the central retry policy.
    private func refreshNow() async {
        switch await target.refreshIfDue() {
        case .notDue, .attempted(.refreshed):
            inputs.pause = .none
        case .attempted(.ended), .attempted(.ownershipLost):
            inputs.pause = .untilNextMoment
            Log.identity.notice("proactive refresh: the session ended or the lease closed; the timer waits")
        case .attempted(.retryLater(let failure)):
            let attempt: RetryAttempt =
                switch inputs.pause {
                case .until(_, let previous): previous.next
                case .none, .untilNextMoment: .first
                }
            switch await target.pauseRemaining() {
            case .lasts(let remaining): inputs.pause = .until(clock.now.advanced(by: remaining), attempt: attempt)
            case .none: inputs.pause = Self.pause(after: failure.failureClass, attempt: attempt, now: clock.now)
            }
            Log.identity.notice("proactive refresh failed transiently; paused")
        }
    }

    /// The pause after a transient failure of `failureClass`.
    private static func pause(after failureClass: FailureClass?, attempt: RetryAttempt, now: ClockReading) -> RefreshPause {
        guard let failureClass else {
            return .untilNextMoment
        }
        switch RetryPolicy.decide(failureClass, profile: .mustSucceed, attempt: attempt, idempotency: .requiresVerification, jitter: .random()) {
        case .retry(let delay), .verifyThenRetry(let delay):
            return .until(now.advanced(by: delay), attempt: attempt)
        case .waitForConnectivity, .waitForCredentials, .park, .giveUp, .interpretRejection, .abandonOwnership, .failAsLocalFault:
            return .untilNextMoment
        }
    }

    /// Records that the loop goes back to waiting, then waits until a moment or a schedule change arrives after
    /// `generation`, or until `deadline`.
    private func waitForChange(since generation: Int, until deadline: ClockReading?) async {
        parkCount += 1
        parkings.notify()
        switch deadline {
        case .some(let deadline):
            _ = await clock.wait(until: deadline, or: signal, since: generation)
        case .none:
            await signal.wait(since: generation)
        }
    }
}

/// What the proactive timer refreshes: the owner's `TokenRefresher` in production (EI 1.10).
package protocol RefreshTarget: Sendable {
    /// Where the stored token stands on this process's estimate of the homeserver clock.
    func phase() async -> TokenPhase
    /// Refreshes when the stored token is due, at a moment the timer chose.
    func refreshIfDue() async -> ProactiveAttempt
    /// How long the pause after a transiently failed refresh still lasts: the timer waits that long, so it never asks
    /// before the refresher would send again.
    func pauseRemaining() async -> PauseLeft
    /// The schedules of the pairs committed from now on.
    func scheduleChanges() -> TrackedStream<TokenSchedule>
}

/// The owner's refresher is the timer's target.
extension TokenRefresher: RefreshTarget {}

extension RefreshTarget {
    /// A target that keeps no pause leaves the timer to the central retry policy.
    package func pauseRemaining() async -> PauseLeft {
        .none
    }
}

/// What is left of the refresher's pause after a transiently failed refresh.
package enum PauseLeft: Sendable, Equatable {
    /// No pause: the timer follows the central retry policy.
    case none
    /// The pause lasts this much longer.
    case lasts(Duration)
}

/// What the runtime tells the timer about the owner's moments (EI 1.10's quiet-moment rule).
package enum RefreshMoment: Sendable, Equatable {
    /// The first sync segment of the lease, or of the last wake, has committed.
    case firstSegmentCommitted
    /// The network path changed (lost, restored, or a new primary interface).
    case pathChanged
    /// The Mac is about to sleep.
    case willSleep
    /// The Mac woke.
    case didWake
}

/// What the proactive timer knows besides the token's phase and the time: the inputs of
/// `ProactiveRefreshTimer.decide(_:now:phase:)`.
package struct RefreshTimerInputs: Sendable, Equatable {
    /// Whether the first sync segment of the lease or of the last wake has committed.
    package var segment: RefreshSegment
    /// Whether the Mac is about to sleep.
    package var power: RefreshPower
    /// When the path last changed.
    package var path: RefreshPathHistory
    /// The pause after a refresh that failed transiently.
    package var pause: RefreshPause

    /// What a timer knows when the lease starts: awake, before the first segment, no path change, no pause.
    package static let atAcquisition = RefreshTimerInputs(
        segment: .awaitingFirstSegment, power: .awake, path: .noChangeSeen, pause: .none)

    /// Inputs from their parts.
    package init(segment: RefreshSegment, power: RefreshPower, path: RefreshPathHistory, pause: RefreshPause) {
        self.segment = segment
        self.power = power
        self.path = path
        self.pause = pause
    }
}

/// Whether the first segment of the lease or of the last wake has committed.
package enum RefreshSegment: Sendable, Equatable {
    /// Not yet: a proactive refresh waits.
    case awaitingFirstSegment
    /// Yes.
    case committed
}

/// Whether the Mac is about to sleep.
package enum RefreshPower: Sendable, Equatable {
    /// Awake.
    case awake
    /// Between `willSleep` and the next wake.
    case asleep
}

/// When the path last changed.
package enum RefreshPathHistory: Sendable, Equatable {
    /// No change seen during this lease.
    case noChangeSeen
    /// At this reading of the timer's continuous clock.
    case changed(at: ClockReading)
}

/// The pause after a failed proactive refresh.
package enum RefreshPause: Sendable, Equatable {
    /// No pause.
    case none
    /// Until this reading of the timer's continuous clock, after this attempt.
    case until(ClockReading, attempt: RetryAttempt)
    /// Until the next moment or schedule change.
    case untilNextMoment
}

/// What the proactive timer does next.
package enum RefreshTimerDecision: Sendable, Equatable {
    /// Refresh now.
    case refreshNow
    /// Wait for a change or this reading of the continuous clock.
    case waitUntil(ClockReading)
    /// Wait for a change.
    case waitForChange
}

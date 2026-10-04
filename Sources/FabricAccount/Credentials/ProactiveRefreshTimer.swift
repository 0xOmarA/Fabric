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
/// ```swift
/// let timer = ProactiveRefreshTimer(refresher: refresher, time: .system)
/// group.addTask { await timer.run(moments) }   // moments fed by the runtime until the lease ends
/// ```
package actor ProactiveRefreshTimer {
    /// The owner's refresher.
    private let refresher: TokenRefresher
    /// The continuous clock the timer sleeps on.
    private let clock: ElapsedClock
    /// Wakes the loop when a moment or a schedule change arrives.
    private let signal = TimerSignal()
    /// Whether the first sync segment of the lease or of the last wake has committed.
    private var segment = SegmentProgress.awaitingFirstSegment
    /// Whether the Mac is about to sleep.
    private var power = PowerPhase.awake
    /// When the path last changed.
    private var path = PathHistory.noChangeSeen
    /// The pause after a refresh that failed transiently.
    private var pause = RefreshPause.none
    /// How many moments the timer has taken into account, so a caller that sent one can wait until it applies
    /// before it moves time (diagnostics and tests, like the coordinator's network follow progress).
    package private(set) var momentsNoted = 0

    /// A timer over `refresher`, sleeping on `time.continuous`. It starts at acquisition, so the first segment
    /// of the lease has not committed yet.
    package init(refresher: TokenRefresher, time: TimeSource) {
        self.refresher = refresher
        clock = ElapsedClock(time.continuous)
    }

    /// Runs until `moments` ends (the lease ends) or the calling task is cancelled.
    package func run(_ moments: AsyncStream<RefreshMoment>) async {
        let schedules = refresher.scheduleChanges()
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for await moment in moments {
                    await self.note(moment)
                }
            }
            group.addTask {
                for await _ in schedules {
                    await self.scheduleChanged()
                }
            }
            group.addTask {
                await self.loop()
            }
            _ = await group.next()
            group.cancelAll()
        }
    }

    /// Takes a moment into account and re-evaluates.
    private func note(_ moment: RefreshMoment) {
        switch moment {
        case .firstSegmentCommitted:
            segment = .committed
        case .pathChanged:
            path = .changed(at: clock.now)
        case .willSleep:
            power = .asleep
        case .didWake:
            power = .awake
            segment = .awaitingFirstSegment
            pause = .none
        }
        momentsNoted += 1
        signal.notify()
    }

    /// A new pair was committed: its schedule replaces the old one and any pause ends.
    private func scheduleChanged() {
        pause = .none
        signal.notify()
    }

    /// Decides, refreshes or waits, until cancelled.
    private func loop() async {
        while !Task.isCancelled {
            let generation = signal.generation
            switch await decision() {
            case .refreshNow:
                await refreshNow()
            case .waitUntil(let deadline):
                await waitForChange(since: generation, until: deadline)
            case .waitForChange:
                await waitForChange(since: generation, until: nil)
            }
        }
    }

    /// What the timer does now.
    private func decision() async -> TimerDecision {
        guard case .awake = power else {
            return .waitForChange
        }
        let now = clock.now
        switch pause {
        case .none: break
        case .until(let end, _) where now < end: return .waitUntil(end)
        case .until: break
        case .untilNextMoment: return .waitForChange
        }
        switch await refresher.phase() {
        case .unscheduled:
            return .waitForChange
        case .notYetDue(let remaining):
            return .waitUntil(now.advanced(by: remaining))
        case .expired:
            return .refreshNow
        case .due:
            guard case .committed = segment else {
                return .waitForChange
            }
            if case .changed(let at) = path, now < at.advanced(by: Self.pathQuietTime) {
                return .waitUntil(at.advanced(by: Self.pathQuietTime))
            }
            return .refreshNow
        }
    }

    /// Refreshes and, on a transient failure, pauses under the central retry policy.
    private func refreshNow() async {
        switch await refresher.refreshIfDue() {
        case .notDue, .attempted(.refreshed), .attempted(.ended), .attempted(.ownershipLost):
            pause = .none
        case .attempted(.retryLater(let failure)):
            let attempt: RetryAttempt =
                switch pause {
                case .until(_, let previous): previous.next
                case .none, .untilNextMoment: .first
                }
            pause = Self.pause(after: failure.failureClass, attempt: attempt, now: clock.now)
            Log.identity.notice("proactive refresh failed transiently; paused")
        }
    }

    /// The pause after a transient failure of `failureClass`.
    private static func pause(after failureClass: FailureClass?, attempt: RetryAttempt, now: ElapsedInstant) -> RefreshPause {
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

    /// Waits until a moment or a schedule change arrives after `generation`, or until `deadline`.
    private func waitForChange(since generation: Int, until deadline: ElapsedInstant?) async {
        let signal = signal
        let clock = clock
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await signal.wait(since: generation) }
            if let deadline {
                group.addTask { try? await clock.sleep(until: deadline) }
            }
            await group.next()
            group.cancelAll()
        }
    }

    /// How long after a path change a proactive refresh waits.
    static let pathQuietTime: Duration = .seconds(5)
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

/// Whether the first segment of the lease or of the last wake has committed.
private enum SegmentProgress: Sendable {
    /// Not yet: a proactive refresh waits.
    case awaitingFirstSegment
    /// Yes.
    case committed
}

/// Whether the Mac is about to sleep.
private enum PowerPhase: Sendable {
    /// Awake.
    case awake
    /// Between `willSleep` and the next wake.
    case asleep
}

/// When the path last changed.
private enum PathHistory: Sendable {
    /// No change seen during this lease.
    case noChangeSeen
    /// At this instant.
    case changed(at: ElapsedInstant)
}

/// The pause after a failed proactive refresh.
private enum RefreshPause: Sendable {
    /// No pause.
    case none
    /// Until this instant, after this attempt.
    case until(ElapsedInstant, attempt: RetryAttempt)
    /// Until the next moment or schedule change.
    case untilNextMoment
}

/// What the timer does next.
private enum TimerDecision: Sendable {
    /// Refresh now.
    case refreshNow
    /// Wait for a change or this instant.
    case waitUntil(ElapsedInstant)
    /// Wait for a change.
    case waitForChange
}

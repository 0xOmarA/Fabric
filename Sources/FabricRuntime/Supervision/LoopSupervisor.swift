package import FabricCore
internal import os

/// Runs one supervised loop of an owned account for the lease and restarts it (backbone 6.4, PN 1.10.2).
///
/// Each run is a fresh loop instance with a fresh `LivenessReporter`. A `.failed` exit is restarted after
/// `RetryPolicy`'s `mustSucceed` backoff, the attempt count reset once a run made progress; nothing about failures
/// is persisted (backbone 6.4). `sessionEnded` and `storageUnavailable` are reported to the health model and the
/// loop is retried under the same backoff, the problem cleared by the first progress of a later run (a credential
/// refresh or freed disk space resumes it without a new lease). `ownershipLost` ends supervision with
/// `SupervisionEnd.ownershipLost`, which tears the account's runtime down. A loop that returns has stopped on the
/// runtime's request (a yield, a quit), so supervision ends normally. A loop that obeys a stop of its own rather than
/// cancellation (the sync engine's `SyncStopSwitch`) is supervised with that stop: one requested before or during a
/// restart backoff ends supervision at once, with no further run, since that run would only return (CR-W13-176). A
/// restart trigger (the watchdog of the sync loop) cancels the running instance and starts a new one at once, logged
/// at `fault`.
///
/// ```swift
/// try await supervisor.supervise(restarts: watchdog, stop: stop) { liveness in SyncLoop(parts: parts(liveness), stop: stop) }
/// ```
package struct LoopSupervisor: Sendable {
    /// The account.
    private let account: AccountKey
    /// Where session and storage problems go.
    private let board: HealthBoard
    /// The continuous clock of backoff delays.
    private let clock: OpenedClock
    /// The activity each run races its restart trigger in (backbone 3.7).
    private let activity: Activity
    /// Backoff jitter.
    private let jitter: SupervisorJitter

    /// A supervisor for `account`'s loops.
    package init(account: AccountKey, board: HealthBoard, time: TimeSource, jitter: SupervisorJitter = .random) {
        self.account = account
        self.board = board
        clock = OpenedClock.continuous(of: time)
        activity = time.activity
        self.jitter = jitter
    }

    /// Runs loops made by `make` until the calling task is cancelled, a loop returns, `stop` is requested while no run
    /// is in progress, or ownership is lost.
    package func supervise<Loop: SupervisedLoop>(
        restarts: any RestartTrigger = NoRestartTrigger(), stop: (any SupervisionStop)? = nil,
        _ make: @escaping @Sendable (LivenessReporter) -> Loop
    ) async throws(SupervisionEnd) {
        var attempt = RetryAttempt.first
        var problem = ReportedProblem.none
        while !Task.isCancelled {
            let liveness = LivenessReporter(loop: Loop.name)
            let outcome = await runOnce(make(liveness), liveness: liveness, restarts: restarts, clearing: problem)
            if liveness.progress > 0 {
                attempt = .first
                problem = .none
            }
            switch outcome {
            case .returned, .cancelled:
                return
            case .restartRequested:
                continue
            case .exited(.ownershipLost):
                throw .ownershipLost
            case .exited(.sessionEnded):
                problem = .reported(.session)
                await board.report(.problem(.sessionEnded), from: .session, account: account)
            case .exited(.storageUnavailable(let failure)):
                problem = .reported(.ownership)
                await board.report(.problem(.storageUnavailable(StorageProblem(failure) ?? .unavailable)), from: .ownership, account: account)
            case .exited(.failed(let failure)):
                Log.sync.error(
                    "loop \(Loop.name.rawValue, privacy: .public) failed (\(failure.name.rawValue, privacy: .public)); restarting after backoff")
            }
            guard await waitOut(RetryPolicy.backoff(profile: .mustSucceed, attempt: attempt, jitter: jitter.next()), unless: stop) else {
                return
            }
            attempt = attempt.next
        }
    }

    /// Waits out a restart backoff of `delay`: `true` once it elapsed, `false` when supervision ends instead because the
    /// calling task was cancelled or `stop` was requested (at once when it already was).
    private func waitOut(_ delay: Duration, unless stop: (any SupervisionStop)?) async -> Bool {
        guard let stop else {
            do {
                try await clock.sleep(for: delay)
                return true
            } catch {
                return false
            }
        }
        switch await stop.sleep(for: delay, on: clock) {
        case .deadline: return true
        case .signalled, .cancelled: return false
        }
    }

    /// One run of `loop`, raced against the restart trigger; while a problem is reported, the run's first progress
    /// clears it.
    private func runOnce<Loop: SupervisedLoop>(
        _ loop: Loop, liveness: LivenessReporter, restarts: any RestartTrigger, clearing problem: ReportedProblem
    ) async -> RunOutcome {
        let generation = restarts.generation
        let board = board
        let account = account
        let label = Loop.name.rawValue
        return await withTrackedTaskGroup(in: activity, of: RunOutcome.self) { group in
            group.addTask("loop.\(label)") {
                do throws(LoopExit) {
                    try await loop.run(liveness: liveness)
                    return Task.isCancelled ? .cancelled : .returned
                } catch {
                    return Task.isCancelled ? .cancelled : .exited(error)
                }
            }
            group.addTask("loop.\(label).restarts") {
                await restarts.restartRequested(since: generation)
                return Task.isCancelled ? .cancelled : .restartRequested
            }
            if case .reported(let source) = problem {
                group.addTask("loop.\(label).progress") {
                    await liveness.waitForProgress(beyond: 0)
                    if !Task.isCancelled {
                        await board.report(.clear, from: source, account: account)
                    }
                    return .cancelled
                }
            }
            var outcome = RunOutcome.cancelled
            while let next = await group.next() {
                if case .cancelled = next, !Task.isCancelled {
                    continue
                }
                outcome = next
                break
            }
            group.cancelAll()
            return outcome
        }
    }
}

/// Why supervision of an account's loops ended other than by cancellation.
package enum SupervisionEnd: Error, Sendable, Equatable {
    /// The writer was fenced: this process lost the account.
    case ownershipLost
}

/// The stop of a loop that ends on its own switch rather than by cancellation (the sync engine's `SyncStopSwitch`,
/// DC 6.3 step 5): the supervisor's wait between two runs ends when it is requested, so a yield or a quit that comes
/// while a failed run's backoff is waited out (the session ended at a retirement, say) ends the supervision at once
/// rather than after the backoff (CR-W13-176).
package protocol SupervisionStop: Sendable {
    /// Waits `delay` on `clock` or until the stop is requested, whichever comes first: `signalled` (at once when it
    /// already is), `deadline`, or `cancelled` when the calling task was cancelled.
    func sleep(for delay: Duration, on clock: OpenedClock) async -> TimedWake
}

/// What asks the supervisor to restart a running loop (the sync loop's watchdog).
package protocol RestartTrigger: Sendable {
    /// The number of restarts requested so far.
    var restartGeneration: Int { get }
    /// Returns once a restart beyond `generation` is requested, or the calling task is cancelled.
    func restartRequested(since generation: Int) async
}

extension RestartTrigger {
    /// The restart generation.
    fileprivate var generation: Int {
        restartGeneration
    }
}

extension DeliveryWatchdog: RestartTrigger {}

/// A trigger that never asks for a restart: loops that only restart after their own exits.
package struct NoRestartTrigger: RestartTrigger {
    /// The trigger.
    package init() {}

    /// Always zero.
    package var restartGeneration: Int {
        0
    }

    /// Waits until the calling task is cancelled.
    package func restartRequested(since generation: Int) async {
        await WakeSignal().wait(since: 0)
    }
}

/// The supervisor's backoff jitter (backbone 4.6); tests fix it so delays are exact.
package struct SupervisorJitter: Sendable {
    /// Draws one factor.
    private let draw: @Sendable () -> Jitter

    /// A source over a drawing function.
    package init(_ draw: @escaping @Sendable () -> Jitter) {
        self.draw = draw
    }

    /// Uniform in (0, 1].
    package static let random = SupervisorJitter { Jitter.random() }

    /// Always 1.
    package static let none = SupervisorJitter { Jitter.none }

    /// The next factor.
    func next() -> Jitter {
        draw()
    }
}

/// How one run ended.
private enum RunOutcome: Sendable, Equatable {
    /// The loop returned: its stop was requested.
    case returned
    /// The surrounding task was cancelled (or a helper child finished).
    case cancelled
    /// The restart trigger fired.
    case restartRequested
    /// The loop threw a typed exit.
    case exited(LoopExit)
}

/// The health problem the supervisor reported for the loop, cleared by later progress.
private enum ReportedProblem: Sendable, Equatable {
    /// None.
    case none
    /// One, from this source.
    case reported(HealthSource)
}

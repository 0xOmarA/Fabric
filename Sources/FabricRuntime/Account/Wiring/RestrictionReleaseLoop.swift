package import FabricCore
internal import FabricStore
package import FabricWork
internal import os

/// Reopens the work a locked or suspended account parked once the restriction lifts (client-server API "Account
/// locking", "Account suspension"; EI 1.11; CR-W0-17), as one supervised loop of the owner.
///
/// It probes at the lease's start, which also ends parks an earlier process left, and then once per `interval`
/// (the maintenance profile's cap, an hour) after the previous probe began: `RestrictionProbe` reopens the oldest
/// `accountRestricted` park, and only when the server no longer refuses it is the rest reopened, so a suspended
/// account makes one refused request per interval and nothing more. When the account's `AccountRestrictionWatch`
/// sees a restriction lift (after a lock, an authenticated request answered; after a suspension, a request of a kind
/// it refused answered, the user's own retry or repeated action included; CR-W0-18), every restricted park is reopened
/// at once; the probe deadline stays where it was. The user's own retry from the queue stays independent of both. Deadlines are
/// the continuous clock's own instants and the loop sleeps until one, never for a distance computed from an earlier
/// reading, so a probe whose deadline passed while the loop was busy, or while it was going to sleep, runs at once
/// rather than an interval late.
///
/// ```swift
/// RestrictionReleaseLoop(probe: probe, watch: context.restrictions, time: environment.time)
/// ```
package struct RestrictionReleaseLoop: SupervisedLoop {
    /// `restrictionRelease`.
    package static let name = LoopName("restrictionRelease")

    /// The lease's probe and release.
    private let probe: RestrictionProbe
    /// The account's restriction as its requests show it.
    private let watch: AccountRestrictionWatch
    /// The clocks; the probe interval runs on the continuous one.
    private let time: TimeSource
    /// The time between two probes.
    private let interval: Duration

    /// A loop over the lease's `probe`, woken by `watch`, probing every `interval` of `time`'s continuous clock.
    package init(probe: RestrictionProbe, watch: AccountRestrictionWatch, time: TimeSource, interval: Duration = RetryProfile.maintenance.cap) {
        self.probe = probe
        self.watch = watch
        self.time = time
        self.interval = interval
    }

    /// Probes now, then reopens or probes at every cause until the lease ends.
    package func run(liveness: LivenessReporter) async throws(LoopExit) {
        let clock = ProbeClock(time.continuous)
        var generation = watch.lifts.generation
        var deadline = clock.elapsed() + interval
        try await probeOnce()
        liveness.progressed()
        while !Task.isCancelled {
            let cause = await nextCause(since: generation, until: deadline, on: clock)
            generation = watch.lifts.generation
            guard !Task.isCancelled else {
                return
            }
            switch cause {
            case .lifted:
                try await releaseAll()
            case .probeDue:
                deadline = clock.elapsed() + interval
                try await probeOnce()
            case .stopped:
                return
            }
            liveness.progressed()
        }
    }

    /// One probe; a probe that went through tells the watch.
    private func probeOnce() async throws(LoopExit) {
        let began = watch.begin()
        let outcome: ProbeOutcome
        do {
            outcome = try await probe.probe()
        } catch {
            throw LoopExit(error)
        }
        switch outcome {
        case .lifted(probe: let first, released: let released):
            watch.probeSucceeded(released: [first] + released, began: began)
        case .refused(let intent):
            Log.intents.info("intent \(intent.description, privacy: .public) is still refused by the account's restriction")
        case .nothingParked, .interrupted:
            break
        }
    }

    /// Reopens every restricted park after a restriction lifted.
    private func releaseAll() async throws(LoopExit) {
        do {
            _ = try await probe.releaseAll()
        } catch {
            throw LoopExit(error)
        }
    }

    /// Waits for a restriction lift after `generation` or the probe `deadline` of `clock`, whichever comes first; a deadline
    /// already passed, even one the clock reached while this was starting to wait, is due at once.
    private func nextCause(since generation: Int, until deadline: Duration, on clock: ProbeClock) async -> ReleaseCause {
        let lifts = watch.lifts
        return await withTaskGroup(of: ReleaseCause.self) { group in
            group.addTask {
                await lifts.wait(since: generation)
                return Task.isCancelled ? .stopped : .lifted
            }
            group.addTask {
                await clock.sleep(deadline)
            }
            let first = await group.next() ?? .stopped
            group.cancelAll()
            return first
        }
    }
}

/// The continuous clock as the release loop reads it: instants are the time elapsed since the loop started, and a
/// sleep waits until such an instant on the clock itself, so an advance between computing a deadline and parking
/// never pushes the wake later (which a sleep for a distance computed from an earlier reading would).
private struct ProbeClock: Sendable {
    /// The time elapsed on the clock since this value was made.
    let elapsed: @Sendable () -> Duration
    /// Sleeps until the clock has run the given time since this value was made, returning `probeDue` (at once when it
    /// has already run that long), or `stopped` when the sleeping task is cancelled.
    let sleep: @Sendable (_ deadline: Duration) async -> ReleaseCause

    /// Reads `clock`, anchored at its current instant.
    init(_ clock: any Clock<Duration>) {
        self = Self.anchored(clock)
    }

    /// The reading of a concrete clock, whose own instants the sleep waits for.
    private static func anchored<Concrete: Clock<Duration>>(_ clock: Concrete) -> ProbeClock {
        let origin = clock.now
        return ProbeClock(
            elapsed: { origin.duration(to: clock.now) },
            sleep: { deadline in
                do {
                    try await clock.sleep(until: origin.advanced(by: deadline), tolerance: nil)
                    return .probeDue
                } catch {
                    return .stopped
                }
            })
    }

    /// A clock of the two closures.
    private init(elapsed: @escaping @Sendable () -> Duration, sleep: @escaping @Sendable (_ deadline: Duration) async -> ReleaseCause) {
        self.elapsed = elapsed
        self.sleep = sleep
    }
}

/// Why the release loop acts.
private enum ReleaseCause: Sendable {
    /// The account's restriction was seen to lift.
    case lifted
    /// The probe interval passed.
    case probeDue
    /// The loop's task was cancelled.
    case stopped
}

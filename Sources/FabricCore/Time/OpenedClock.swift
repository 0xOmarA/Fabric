/// A point on an `OpenedClock`: the time since the clock was opened (backbone 3.7, CR-W13-19).
///
/// Instants of an existential `Clock` cannot be stored or compared without the concrete type, so every component measures
/// deadlines, pauses and windows as a distance from one origin. This one type replaces FabricNet's `NetInstant`,
/// FabricMedia's `MediaInstant`, FabricVoIP's `CallInstant` and FabricAccount's `ElapsedInstant` as their packages
/// migrate.
package struct ClockReading: Sendable, Hashable, Comparable {
    /// The time since the clock's origin.
    package let sinceOrigin: Duration

    /// The reading `sinceOrigin` after the origin.
    package init(sinceOrigin: Duration) {
        self.sinceOrigin = sinceOrigin
    }

    /// The reading `duration` later.
    package func advanced(by duration: Duration) -> ClockReading {
        ClockReading(sinceOrigin: sinceOrigin + duration)
    }

    /// The duration from `self` to `later`, negative when `later` is earlier.
    package func duration(to later: ClockReading) -> Duration {
        later.sinceOrigin - sinceOrigin
    }

    /// Orders by distance from the origin.
    package static func < (lhs: ClockReading, rhs: ClockReading) -> Bool { lhs.sinceOrigin < rhs.sinceOrigin }
}

/// How an `OpenedClock.wait(until:or:since:)` ended.
package enum TimedWake: Sendable, Equatable {
    /// The signal moved past the generation first.
    case signalled
    /// The deadline came first.
    case deadline
    /// The waiting task was cancelled.
    case cancelled
}

/// A clock of `TimeSource` opened once, so a component reads the time and sleeps until a reading without knowing the
/// clock's concrete type (backbone 3.7, CR-W13-19).
///
/// It replaces the per-module wrappers (`NetClock`, `MeasuredClock`, `SyncClock`, `EngineClock`, `MediaClock`,
/// `CallClock` and both `ElapsedClock`s) as their packages migrate. On the system's continuous clock it sleeps through
/// `SystemSleep`, whose cancellation releases its timer at once (CR-W13-3); on any other clock it sleeps on the clock,
/// which a manual test clock makes a tracked wait. `wait(until:or:since:)` replaces the
/// `withTaskGroup { sleep } { signal }` races: two tracked children, the first to end decides.
///
/// ```swift
/// let clock = OpenedClock.continuous(of: time)
/// let generation = signal.generation
/// switch await clock.wait(until: clock.now.advanced(by: .seconds(60)), or: signal, since: generation) { ... }
/// ```
package struct OpenedClock: Sendable {
    /// The duration since the clock was opened.
    private let read: @Sendable () -> Duration
    /// Sleeps until the clock reads at least the given duration since it was opened, counting what the census asks.
    private let sleeper: @Sendable (Duration, SleepLeeway, SleepCounting) async throws(CancellationError) -> Void
    /// The activity whose tracked children the races run as.
    private let activity: Activity
    /// Where this clock's sleepers and system timers are counted (backbone 6.4).
    private let counting: SleepCounting

    /// `clock` opened now; races run as tracked children of `activity`.
    package init(_ clock: any Clock<Duration>, activity: Activity) {
        self = Self.opened(clock, activity: activity)
    }

    /// The continuous clock of `time` (deadlines, backoff, observation windows), opened now.
    package static func continuous(of time: TimeSource) -> OpenedClock {
        OpenedClock(time.continuous, activity: time.activity)
    }

    /// The suspending clock of `time` (awake-time staleness), opened now.
    package static func suspending(of time: TimeSource) -> OpenedClock {
        OpenedClock(time.suspending, activity: time.activity)
    }

    /// This clock with every sleep counted in `census` (backbone 6.4, CR-W13-70): `timers.clockSleepers` is the number
    /// of tasks inside `sleep` on it now, and on the system clock `timers.systemSleep` is the number of `SystemSleep`
    /// timers they armed and have not yet fired or cancelled. A component that sleeps per request counts its clock, so
    /// a sleep a cancellation failed to release (CR-W13-3) shows as one live timer per request.
    package func counted(in census: ResourceCensus) -> OpenedClock {
        OpenedClock(
            read: read, sleeper: sleeper, activity: activity,
            counting: .counted(
                sleepers: census.counter(CensusName("timers.clockSleepers")), timers: census.counter(CensusName("timers.systemSleep"))))
    }

    /// The current reading.
    package var now: ClockReading {
        ClockReading(sinceOrigin: read())
    }

    /// The duration since the clock was opened.
    package func elapsed() -> Duration {
        read()
    }

    /// Sleeps until `deadline`, returning at once when it has passed; throws `CancellationError` when the task is
    /// cancelled first.
    package func sleep(until deadline: ClockReading) async throws(CancellationError) {
        try await countedSleep(deadline.sinceOrigin, leeway: .exact)
    }

    /// Sleeps for `duration` from now.
    package func sleep(for duration: Duration) async throws(CancellationError) {
        try await countedSleep(read() + duration, leeway: .exact)
    }

    /// Sleeps until the clock reads `reading`, counted as a clock sleeper for as long as the sleep lasts.
    private func countedSleep(_ reading: Duration, leeway: SleepLeeway) async throws(CancellationError) {
        switch counting {
        case .uncounted:
            try await sleeper(reading, leeway, counting)
        case .counted(let sleepers, _):
            sleepers.opened()
            defer { sleepers.closed() }
            try await sleeper(reading, leeway, counting)
        }
    }

    /// Waits until `deadline` or until `signal` moves past `generation`, whichever comes first, without parking when
    /// either has already happened. A cancelled task ends the wait with `.cancelled`.
    package func wait(until deadline: ClockReading, or signal: WakeSignal, since generation: Int, leeway: SleepLeeway = .exact) async -> TimedWake {
        guard !Task.isCancelled else {
            return .cancelled
        }
        guard signal.generation == generation else {
            return .signalled
        }
        guard now < deadline else {
            return .deadline
        }
        let label = Activity.currentLabel ?? "OpenedClock.wait"
        return await withTrackedTaskGroup(in: activity, of: TimedWake.self) { group in
            group.addTask("\(label).deadline") { [self] in
                do {
                    try await countedSleep(deadline.sinceOrigin, leeway: leeway)
                    return .deadline
                } catch {
                    return .cancelled
                }
            }
            group.addTask("\(label).signal") {
                await signal.wait(since: generation)
                return Task.isCancelled ? .cancelled : .signalled
            }
            let first = await group.next() ?? .cancelled
            group.cancelAll()
            return first
        }
    }

    /// Waits for `duration` from now or until `signal` moves past `generation`, whichever comes first.
    package func wait(for duration: Duration, or signal: WakeSignal, since generation: Int, leeway: SleepLeeway = .exact) async -> TimedWake {
        await wait(until: now.advanced(by: duration), or: signal, since: generation, leeway: leeway)
    }

    /// Builds the closures over the concrete clock type.
    ///
    /// `Clock.sleep` throws untyped errors, but a clock only ends a sleep early on cancellation, so any error it throws
    /// is reported as `CancellationError`: every caller stops waiting either way.
    private static func opened<Concrete: Clock<Duration>>(_ clock: Concrete, activity: Activity) -> OpenedClock {
        if let system = clock as? ContinuousClock {
            let systemOrigin = system.now
            return OpenedClock(
                read: { systemOrigin.duration(to: system.now) },
                sleeper: { reading, leeway, counting throws(CancellationError) in
                    switch counting {
                    case .uncounted:
                        try await SystemSleep.sleep(until: systemOrigin.advanced(by: reading), leeway: leeway)
                    case .counted(_, let timers):
                        try await SystemSleep.sleep(until: systemOrigin.advanced(by: reading), leeway: leeway, countingIn: timers)
                    }
                },
                activity: activity, counting: .uncounted)
        }
        let origin = clock.now
        return OpenedClock(
            read: { origin.duration(to: clock.now) },
            sleeper: { reading, leeway, _ throws(CancellationError) in
                do {
                    try await clock.sleep(until: origin.advanced(by: reading), tolerance: leeway.tolerance)
                } catch {
                    throw CancellationError()
                }
            },
            activity: activity, counting: .uncounted)
    }

    /// A clock from its closures.
    private init(
        read: @escaping @Sendable () -> Duration,
        sleeper: @escaping @Sendable (Duration, SleepLeeway, SleepCounting) async throws(CancellationError) -> Void,
        activity: Activity, counting: SleepCounting
    ) {
        self.read = read
        self.sleeper = sleeper
        self.activity = activity
        self.counting = counting
    }
}

/// How late a sleep may end so the system can wake for several timers at once: a deadline whose exact instant matters
/// sleeps `exact` (the system's own default leeway); a periodic check that only needs to run now and then gives its
/// timer room.
package enum SleepLeeway: Sendable, Equatable {
    /// The system's default.
    case exact
    /// Up to this much after the deadline.
    case upTo(Duration)

    /// As a clock's sleep tolerance.
    var tolerance: Duration? {
        switch self {
        case .exact: nil
        case .upTo(let leeway): leeway
        }
    }
}

/// Where an `OpenedClock` counts its sleeps (backbone 6.4).
private enum SleepCounting: Sendable {
    /// Nowhere: a clock no census was given.
    case uncounted
    /// Sleepers in `sleepers`, and on the system clock the timers they armed in `timers`.
    case counted(sleepers: LiveCounter, timers: LiveCounter)
}

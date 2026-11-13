internal import Foundation

/// The clocks a component may use; production values are the system clocks (backbone 3.7).
///
/// Every clock is injected, so tests drive deadlines, backoff and recency with a test clock and no
/// behaviour reads the wall clock (Law 14). `continuous` counts sleep (deadlines, backoff, observation
/// windows: after a wake, expired deadlines fire at once); `suspending` stops during sleep (awake-time
/// staleness of the watchdog and yield escalation).
package struct TimeSource: Sendable {
    /// Continues during sleep: deadlines, backoff, observation windows.
    package let continuous: any Clock<Duration>
    /// Stops during sleep: awake-time measurements.
    package let suspending: any Clock<Duration>
    /// The tracked tasks of the process (CR-W13-19): `.untracked` with the system clocks, a tracked activity with a
    /// manual test clock, whose `advance` returns once it is quiescent.
    package let activity: Activity
    /// The Mac's own wall clock, read only where the homeserver's clock is unknown and something the user asked for
    /// must not wait for it (`MacClock`).
    package let mac: MacClock
    /// The continuous clock read as `ContinuousClock` instants.
    private let continuousReading: ContinuousReading

    /// A source over the given clocks whose tasks are counted by `activity`, with `mac` as the Mac's clock.
    package init(continuous: any Clock<Duration>, suspending: any Clock<Duration>, activity: Activity, mac: MacClock) {
        self.continuous = continuous
        self.suspending = suspending
        self.activity = activity
        self.mac = mac
        continuousReading = ContinuousReading(continuous)
    }

    /// A source over the given clocks whose Mac clock reads `MacClock.reference` when the source is made and moves
    /// with `continuous`: a source built by a test or a tool, which never reads the real wall clock.
    package init(continuous: any Clock<Duration>, suspending: any Clock<Duration>, activity: Activity) {
        self.init(
            continuous: continuous, suspending: suspending, activity: activity,
            mac: MacClock.following(continuous, from: MacClock.reference))
    }

    /// The system clocks; nothing is tracked.
    package static let system = TimeSource(
        continuous: ContinuousClock(), suspending: SuspendingClock(), activity: .untracked, mac: .system)

    /// The continuous clock's current reading as a `ContinuousClock` instant (CR-W6-4): the instant that stamps
    /// `Received.receivedAt`, `CommitContext.now` and attention facts, so arrival classification, the 120 s rules
    /// and ring timing move with an injected clock exactly as they move with the system clock. Equal to
    /// `ContinuousClock.now` for the system clocks.
    package var continuousNow: ContinuousClock.Instant {
        continuousReading.now
    }
}

/// The Mac's wall clock as an instant on the homeserver's scale (milliseconds since the Unix epoch).
///
/// Nothing decides on it while the homeserver's clock is known (Law 14): the homeserver's `Date` sets every persisted
/// deadline. It stands in only where no response gave a readable `Date` (a proxy that drops or doubles the header), so
/// that a send or a verification the user asked for never waits for a server clock that will not come
/// (`ObservedHomeserverClock`). Production reads the system's realtime clock; a test's clock follows its manual
/// continuous clock from an instant it chooses.
///
/// ```swift
/// let mac = MacClock.following(manual.continuous, from: MacClock.reference.advanced(by: .seconds(86_400)))
/// let now = time.mac.now()
/// ```
package struct MacClock: Sendable {
    /// Produces the current reading.
    private let read: @Sendable () -> ServerInstant

    /// A clock answering `read`.
    package init(reading read: @escaping @Sendable () -> ServerInstant) {
        self.read = read
    }

    /// The system's realtime clock, to the millisecond.
    package static let system = MacClock {
        ServerInstant(milliseconds: Int64(clamping: clock_gettime_nsec_np(CLOCK_REALTIME) / 1_000_000))
    }

    /// The instant a test's Mac clock starts at unless it chooses another: 2026-10-26 09:00:00 UTC, the start of
    /// `MemoryHomeserver`'s clock.
    package static let reference = ServerInstant(milliseconds: 1_793_005_200_000)

    /// A clock reading `start` now and moving with `clock`.
    package static func following(_ clock: any Clock<Duration>, from start: ServerInstant) -> MacClock {
        let reading = ContinuousReading(clock)
        let origin = reading.now
        return MacClock { start.advanced(by: origin.duration(to: reading.now)) }
    }

    /// The Mac's time now.
    package func now() -> ServerInstant {
        read()
    }
}

/// A continuous clock whose readings are also `ContinuousClock` instants (backbone 3.7, CR-W6-4).
///
/// `CommitContext`, `Received` and attention facts hold `ContinuousClock.Instant` values, and instants made in
/// different components are compared (an observation window spans two receipts; a ring's time since receipt is a
/// later transaction's `now` minus an earlier receipt). A clock that states its own readings this way gives every
/// component the same instants, however many `TimeSource` values wrap it.
package protocol ContinuousInstantClock: Clock<Duration> {
    /// The current reading as a `ContinuousClock` instant.
    var continuousInstant: ContinuousClock.Instant { get }
}

/// The system's continuous clock states its readings as they are.
extension ContinuousClock: ContinuousInstantClock {
    /// `ContinuousClock.now`.
    package var continuousInstant: ContinuousClock.Instant {
        .now
    }
}

/// Reads any continuous clock as `ContinuousClock` instants (CR-W6-4).
///
/// A `ContinuousInstantClock` answers itself. Any other clock is anchored once, when the reading is made: the
/// system instant at that moment plus the clock's elapsed time since then, so the readings of one value (and of
/// every copy of it) are consistent with each other and move exactly as the clock moves.
///
/// ```swift
/// let reading = ContinuousReading(time.continuous)
/// let receivedAt = reading.now
/// ```
package struct ContinuousReading: Sendable {
    /// Produces the current reading.
    private let read: @Sendable () -> ContinuousClock.Instant

    /// A reading of `clock`.
    package init(_ clock: any Clock<Duration>) {
        if let stating = clock as? any ContinuousInstantClock {
            read = { stating.continuousInstant }
        } else {
            read = Self.anchored(clock)
        }
    }

    /// The clock's current reading.
    package var now: ContinuousClock.Instant {
        read()
    }

    /// Readings of a clock that cannot state them: anchored at the system instant of this call.
    private static func anchored<Concrete: Clock<Duration>>(_ clock: Concrete) -> @Sendable () -> ContinuousClock.Instant {
        let origin = clock.now
        let anchor = ContinuousClock.now
        return { anchor.advanced(by: origin.duration(to: clock.now)) }
    }
}

/// One reading of the machine's raw monotonic clock (`CLOCK_MONOTONIC_RAW`, nanoseconds since boot) taken next to the
/// system's continuous instant (backbone 2.3, 3.7; CR-W13-37).
///
/// FabricSync's `MachineClock.system` stamps sync receipts with it, so a receipt is comparable across every process of
/// the machine; the reading lives here because FabricCore/Time is the one place that reads real clocks. A decision
/// reads it only through an injected `MachineClock`, so a test stamps on its manual clock instead.
///
/// ```swift
/// let reading = MachineInstant.now()
/// let offset = reading.continuous.duration(to: receivedAt)    // where the receipt lies from now
/// ```
package struct MachineInstant: Sendable {
    /// The raw monotonic clock in nanoseconds since boot.
    package let nanosecondsSinceBoot: Int64
    /// The system's continuous instant read with it.
    package let continuous: ContinuousClock.Instant

    /// Reads both clocks now.
    package static func now() -> MachineInstant {
        let raw = Int64(clamping: clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW))
        return MachineInstant(nanosecondsSinceBoot: raw, continuous: ContinuousClock.now)
    }

    /// A reading from its parts.
    private init(nanosecondsSinceBoot: Int64, continuous: ContinuousClock.Instant) {
        self.nanosecondsSinceBoot = nanosecondsSinceBoot
        self.continuous = continuous
    }
}

/// A point on the homeserver's clock, persisted as milliseconds (backbone 3.7).
///
/// Persisted deadlines (ring end, verification expiry, token refresh schedule) use the homeserver's own
/// clock, taken from the HTTP `Date` header of its responses, so federation skew and local clock changes
/// never move them; persisted state never holds a local clock instant.
package struct ServerInstant: Sendable, Hashable, Comparable {
    /// Milliseconds since the Unix epoch on the homeserver's clock.
    package let milliseconds: Int64

    /// The instant at `milliseconds` since the epoch.
    package init(milliseconds: Int64) {
        self.milliseconds = milliseconds
    }

    /// The instant `duration` later, saturating at the ends of the `Int64` range rather than trapping, so
    /// a "never" deadline written as a huge duration stays representable. The sum is taken in `Int128`
    /// milliseconds (whole milliseconds of the duration, truncated toward zero), which no `Duration` can
    /// overflow, and only the result is clamped, so a huge negative duration from a recent instant still
    /// lands on `.min`.
    package func advanced(by duration: Duration) -> ServerInstant {
        let sum = Int128(milliseconds) + duration.attoseconds / 1_000_000_000_000_000
        return ServerInstant(milliseconds: Int64(clamping: sum))
    }

    /// The duration from `self` to `later`.
    package func duration(to later: ServerInstant) -> Duration {
        .milliseconds(later.milliseconds) - .milliseconds(milliseconds)
    }

    /// Orders by milliseconds.
    package static func < (lhs: Self, rhs: Self) -> Bool { lhs.milliseconds < rhs.milliseconds }
}

/// How long an event waited at its homeserver before this process received it (backbone 3.7, PN 1.3.4).
///
/// The server's `unsigned.age` at receipt, clamped below at zero and, when the response's observation
/// window is continuous, above at the window's span. Evidence for arrival classification only: tuwunel
/// measures it against the sending server's clock (F21), so it never sets a deadline.
package struct EventAge: Sendable, Hashable, Comparable {
    /// The clamped age, never negative.
    package let duration: Duration

    /// The clamped age of an event from its reported `unsigned.age`; `.unknown(.notReportedByServer)`
    /// when the field was absent, never zero.
    package static func atReceipt(reportedMilliseconds: Int64?, window: ObservationWindow) -> Knowledge<EventAge> {
        guard let reportedMilliseconds else {
            return .unknown(.notReportedByServer)
        }
        let nonNegative = max(Duration.milliseconds(reportedMilliseconds), .zero)
        switch window {
        case .continuous(let span):
            return .known(EventAge(duration: min(nonNegative, max(span, .zero))))
        case .unobserved:
            return .known(EventAge(duration: nonNegative))
        }
    }

    /// Orders by duration.
    package static func < (lhs: EventAge, rhs: EventAge) -> Bool { lhs.duration < rhs.duration }

    /// Wraps a clamped duration.
    private init(duration: Duration) {
        self.duration = duration
    }
}

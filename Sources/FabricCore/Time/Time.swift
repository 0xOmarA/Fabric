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

    /// A source over the given clocks.
    package init(continuous: any Clock<Duration>, suspending: any Clock<Duration>) {
        self.continuous = continuous
        self.suspending = suspending
    }

    /// The system clocks.
    package static let system = TimeSource(continuous: ContinuousClock(), suspending: SuspendingClock())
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

    /// The instant `duration` later (saturating).
    package func advanced(by duration: Duration) -> ServerInstant {
        let (milliseconds, overflow) = self.milliseconds.addingReportingOverflow(Self.milliseconds(of: duration))
        return ServerInstant(milliseconds: overflow ? (duration < .zero ? .min : .max) : milliseconds)
    }

    /// The duration from `self` to `later`.
    package func duration(to later: ServerInstant) -> Duration {
        .milliseconds(later.milliseconds) - .milliseconds(milliseconds)
    }

    /// Orders by milliseconds.
    package static func < (lhs: Self, rhs: Self) -> Bool { lhs.milliseconds < rhs.milliseconds }

    /// Whole milliseconds of a duration, truncated.
    private static func milliseconds(of duration: Duration) -> Int64 {
        let components = duration.components
        return components.seconds * 1_000 + components.attoseconds / 1_000_000_000_000_000
    }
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

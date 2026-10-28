/// The one allowed reading of real time for diagnostics (backbone 3.7, CR-W13-19): migration step times, segment
/// transaction times, the keychain self-test, host output timestamps, launch milestones.
///
/// Its readings may be logged or reported. They are never an input to a decision and never asserted by a gating test
/// (owner decision 18): `DiagnosticDuration` is deliberately not `Comparable`, so a reading cannot be checked against a
/// budget without first being unwrapped for a report.
///
/// ```swift
/// let watch = Stopwatch.start()
/// try migrate(step)
/// Log.store.info("migration step took \(watch.elapsed(), privacy: .public)")
/// ```
package struct Stopwatch: Sendable {
    /// The system's continuous instant at the start.
    private let started: ContinuousClock.Instant

    /// A stopwatch started now.
    package static func start() -> Stopwatch {
        Stopwatch(started: ContinuousClock.now)
    }

    /// The real time since the start, for logs and reports only.
    package func elapsed() -> DiagnosticDuration {
        DiagnosticDuration(started.duration(to: ContinuousClock.now))
    }

    /// A stopwatch started at `started`.
    private init(started: ContinuousClock.Instant) {
        self.started = started
    }
}

/// A real-time duration measured for diagnostics (backbone 3.7): reported, never compared.
package struct DiagnosticDuration: Sendable, CustomStringConvertible {
    /// The duration, for a report or a log field that takes one.
    package let reported: Duration

    /// Wraps a measured duration.
    package init(_ reported: Duration) {
        self.reported = reported
    }

    /// The duration in milliseconds, for reports.
    package var milliseconds: Double {
        let parts = reported.components
        return Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1_000_000_000_000_000
    }

    /// The milliseconds with three decimals, as logs and reports print them.
    package var description: String {
        "\((milliseconds * 1_000).rounded() / 1_000) ms"
    }
}

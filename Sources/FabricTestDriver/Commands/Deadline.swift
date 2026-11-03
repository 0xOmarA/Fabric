internal import Foundation

/// The instant by which a command must answer, and the one way the driver waits for another application.
///
/// Waiting spins the main run loop in 50 ms slices instead of sleeping, so `NSWorkspace`'s running-application list,
/// LaunchServices completions and the Accessibility tree keep updating while a command waits; the channel ignores its
/// poll timer while a command runs (`DriverChannel`), so a nested slice never starts a second command.
struct Deadline {
    /// The instant itself.
    let instant: ContinuousClock.Instant
    /// Where the deadline reads the time.
    let clock: DeadlineClock

    /// A deadline `milliseconds` from now on the system's continuous clock, which the driver waits on: the windows and
    /// processes it drives answer in real time.
    static func after(milliseconds: Int) -> Deadline {
        after(milliseconds: milliseconds, on: .system)
    }

    /// A deadline `milliseconds` from `clock`'s reading now, read on `clock` from then on; the driver's tests pass a
    /// clock they move by hand.
    static func after(milliseconds: Int, on clock: DeadlineClock) -> Deadline {
        Deadline(instant: clock.now() + .milliseconds(milliseconds), clock: clock)
    }

    /// Whether the deadline has passed.
    var hasPassed: Bool { clock.now() >= instant }

    /// A deadline that ends at `milliseconds` from now or at this one, whichever comes first, for a step that must
    /// leave time to clean up (quitting System Settings, closing Notification Center).
    func capped(atMilliseconds milliseconds: Int) -> Deadline {
        Deadline(instant: min(instant, clock.now() + .milliseconds(milliseconds)), clock: clock)
    }

    /// Calls `attempt` until it returns a value or the deadline passes, spinning the run loop between attempts.
    func poll<Value>(every interval: Duration = .milliseconds(100), _ attempt: () -> Value?) -> Value? {
        while true {
            if let value = attempt() {
                return value
            }
            guard !hasPassed else {
                return nil
            }
            Self.spin(for: interval)
        }
    }

    /// Lets the run loop work for `duration` (bounded by nothing else; callers keep their own deadline).
    static func spin(for duration: Duration) {
        let end = ContinuousClock.now + duration
        while ContinuousClock.now < end {
            _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05))
        }
    }
}

/// The time a deadline is read against: the system's continuous clock in the driver, a reading the test moves in its
/// tests, so a walk's deadline handling is checked without waiting.
struct DeadlineClock: Sendable {
    /// The current reading.
    let now: @Sendable () -> ContinuousClock.Instant

    /// The system's continuous clock.
    static let system = DeadlineClock { .now }
}

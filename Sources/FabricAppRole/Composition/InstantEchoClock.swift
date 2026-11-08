package import FabricCore
package import FabricPresentation
package import FabricRuntime

/// The echo clock of the app's timelines (DESIGN C40, 3.12.2): the wall time when the window's parts were built, moved on
/// by the process's continuous clock. Production follows the Mac's clock; a test host's manual clock drives the echoes'
/// stamps and their 2 s pending look as it drives every other instant, so a held send turns grey only when that clock
/// is advanced.
///
/// ```swift
/// let echoes = InstantEchoClock(clock: TimeSourceInstantClock(time))
/// TimelineContext(..., clock: echoes)
/// ```
package struct InstantEchoClock: EchoClock {
    /// The continuous clock.
    private let clock: any InstantClock
    /// The continuous instant the wall time was read at.
    private let start: ContinuousClock.Instant
    /// The wall time then.
    private let wallStart: ServerInstant

    /// A clock reading `wall` now and moving with `clock`.
    package init(clock: any InstantClock, wall: ServerInstant = SystemEchoClock().now()) {
        self.clock = clock
        start = clock.now()
        wallStart = wall
    }

    /// The wall time now.
    package func now() -> ServerInstant {
        wallStart.advanced(by: start.duration(to: clock.now()))
    }

    /// Sleeps on the continuous clock until it reads `instant`.
    package func sleep(until instant: ServerInstant) async throws {
        try await clock.sleep(until: start.advanced(by: wallStart.duration(to: instant)))
    }
}

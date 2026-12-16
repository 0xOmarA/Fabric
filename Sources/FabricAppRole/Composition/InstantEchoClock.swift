package import FabricCore
package import FabricPresentation
package import FabricRuntime

/// The echo clock of a test host's timelines (DESIGN C40, 3.12.2): the wall time when the window's parts were built,
/// moved on by the process's continuous clock. A test host's manual clock drives the echoes' stamps and their 2 s
/// pending look as it drives every other instant, so a held send turns grey only when that clock is advanced. The
/// running app uses `WallEchoClock`, which follows the Mac's clock.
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
    nonisolated package func now() -> ServerInstant {
        wallStart.advanced(by: start.duration(to: clock.now()))
    }

    /// Sleeps on the continuous clock until it reads `instant`.
    package func sleep(until instant: ServerInstant) async throws {
        try await clock.sleep(until: start.advanced(by: wallStart.duration(to: instant)))
    }
}

/// The echo clock of the running app (DESIGN C40, C45, 3.12.2): the Mac's wall clock, read at every `now()`, so echo
/// stamps and the day dividers' "Today" follow the clock as NTP corrects it and as the user changes it, never a
/// projection that drifts from it over days of uptime. A reading keeps the continuous clock's instant beside the wall
/// time, so an echo stamped before the user set the clock is told on the clock as it is set now (`wallTime(of:)`), and
/// its 2 s pending look counts 2 s of real time whatever the clock was set to meanwhile. Waits run on the continuous
/// clock for the wall-clock distance left when they start; a wake that comes early because the wall clock moved is
/// checked against `now()` again by its caller.
///
/// ```swift
/// let echoes = WallEchoClock(clock: TimeSourceInstantClock(time))
/// TimelineContext(..., clock: echoes)
/// ```
package struct WallEchoClock: EchoClock {
    /// The continuous clock waits run on.
    private let clock: any InstantClock
    /// The wall clock read.
    private let wall: any EchoClock

    /// A clock reading `wall` (the system's unless a test gives its own) and waiting on `clock`.
    package init(clock: any InstantClock, wall: any EchoClock = SystemEchoClock()) {
        self.clock = clock
        self.wall = wall
    }

    /// The wall time now.
    nonisolated package func now() -> ServerInstant {
        wall.now()
    }

    /// Sleeps on the continuous clock for the wall-clock distance to `instant` (none when it has passed).
    package func sleep(until instant: ServerInstant) async throws {
        let left = max(.zero, now().duration(to: instant))
        try await clock.sleep(until: clock.now().advanced(by: left))
    }

    /// The wall time with the continuous clock's instant beside it.
    package func reading() -> EchoClockReading {
        EchoClockReading(wall: wall.now(), steady: clock.now())
    }

    /// The wall time now, less the continuous time that has passed since `reading`: the moment of the reading on the
    /// clock as it is set now, however the user or NTP set it since.
    package func wallTime(of reading: EchoClockReading) -> ServerInstant {
        guard let steady = reading.steady else {
            return reading.wall
        }
        return now().advanced(by: .zero - steady.duration(to: clock.now()))
    }
}

/// The readings a bench scenario measures with (ES 1.10): the uptime instants that date a room switch, a keystroke or an
/// echo, and the process's CPU time over an idle phase.
///
/// They are measurements for the bench's report, never an input to a decision (docs/TESTING.md rule 4). The running
/// bench bundle reads the system's clocks (`SystemPerfReadings`); the in-process tests of the driver pass readings they
/// script, so a scenario's sample counts and its control flow never depend on how fast the machine is.
///
/// ```swift
/// let driver = PerfScenarioDriver(window: window, meter: meter, time: time, readings: SystemPerfReadings(), pacing: .bench)
/// ```
nonisolated package protocol PerfReadings: Sendable {
    /// The uptime instant now.
    func uptime() -> UptimeInstant
    /// The process's CPU time so far, in nanoseconds.
    func processCPU() -> UInt64
}

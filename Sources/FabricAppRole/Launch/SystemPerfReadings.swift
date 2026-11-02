internal import Foundation

/// The bench's readings of the system's clocks (ES 1.10): `CLOCK_UPTIME_RAW` for instants, `CLOCK_PROCESS_CPUTIME_ID`
/// for the process's CPU time. It is a clock adapter of lint L18 (`scripts/allow/L18.txt`): every reading here goes into
/// a launch milestone or a bench result, never into a decision or a gating assertion (docs/TESTING.md rule 4).
nonisolated package struct SystemPerfReadings: PerfReadings {
    /// The system's readings.
    package init() {}

    /// `UptimeInstant.now()`.
    package func uptime() -> UptimeInstant {
        UptimeInstant.now()
    }

    /// The kernel's CPU time of this process.
    package func processCPU() -> UInt64 {
        clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
    }
}

nonisolated extension UptimeInstant {
    /// The instant now, on `CLOCK_UPTIME_RAW`: the clock ES 1.10 measures cold launch on, for milestones and bench
    /// results only.
    package static func now() -> UptimeInstant {
        UptimeInstant(nanoseconds: clock_gettime_nsec_np(CLOCK_UPTIME_RAW))
    }
}

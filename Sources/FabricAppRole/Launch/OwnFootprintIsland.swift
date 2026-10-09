internal import Foundation

/// The app's own physical footprint, read in-process with `proc_pid_rusage(getpid(), RUSAGE_INFO_V4)`: the measure
/// backbone 9.1 names (`phys_footprint`), which the bench bundle's `app.memory` and `app.mediaScroll` report (ES 1.10).
///
/// This is the unsafe island of backbone 1.6 for the app role: the call fills a `rusage_info_v4` through a pointer
/// rebound to `rusage_info_t`. Reading the process's own figure needs no tool that inspects another process, so a
/// hardened bundle never asks the owner for anything; the values leave the file as plain byte counts.
///
/// ```swift
/// let reading = try AppFootprint.read()      // reading.current, reading.lifetimeMaximum
/// ```
nonisolated enum AppFootprint {
    /// The footprint now and its maximum over the process's life.
    static func read() throws(AppFootprintFailure) -> AppFootprintReading {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            unsafe pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rebound in
                unsafe proc_pid_rusage(getpid(), RUSAGE_INFO_V4, rebound)
            }
        }
        guard status == 0 else {
            throw .unreadable(errno: errno)
        }
        return AppFootprintReading(current: info.ri_phys_footprint, lifetimeMaximum: info.ri_lifetime_max_phys_footprint)
    }
}

/// One reading of the app's physical footprint, in bytes.
nonisolated struct AppFootprintReading: Sendable, Equatable {
    /// The footprint now.
    let current: UInt64
    /// The largest footprint since the process started.
    let lifetimeMaximum: UInt64
}

/// Why the footprint could not be read.
nonisolated enum AppFootprintFailure: Error, Sendable, Equatable {
    /// `proc_pid_rusage` failed with this `errno`.
    case unreadable(errno: Int32)
}

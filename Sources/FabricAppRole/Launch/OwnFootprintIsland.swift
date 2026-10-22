internal import Foundation
internal import Synchronization

/// The app's own physical footprint, read in-process with `proc_pid_rusage(getpid(), RUSAGE_INFO_V4)`: the measure
/// backbone 9.1 names (`phys_footprint`), which the bench bundle's `app.memory` and `app.mediaScroll` report (ES 1.10).
///
/// This is the unsafe island of backbone 1.6 for the app role: the call fills a `rusage_info_v4` through a pointer
/// rebound to `rusage_info_t`. Reading the process's own figure needs no tool that inspects another process, so a
/// hardened bundle never asks the owner for anything; the values leave the file as plain byte counts, folded by
/// `AppFootprintHighWater`.
///
/// ```swift
/// let reading = try AppFootprint.read()      // reading.current, reading.lifetimeMaximum
/// ```
nonisolated enum AppFootprint {
    /// The high-water mark of every reading this process takes, so the maximum it answers never falls below a
    /// footprint an earlier reading saw.
    static let highWater = AppFootprintHighWater()

    /// The footprint now and its maximum over the process's life, folded into `highWater`.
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
        return highWater.fold(current: info.ri_phys_footprint, kernelLifetimeMaximum: info.ri_lifetime_max_phys_footprint)
    }
}

/// The largest physical footprint the app's readings have seen: the kernel's lifetime maximum and every current
/// figure read so far, whichever is larger (PN 4.4).
///
/// The kernel moves `ri_lifetime_max_phys_footprint` after the balance it tracks, so one `rusage_info_v4` can answer a
/// current footprint above the lifetime maximum, and a peak the kernel never caught up with stays below a footprint a
/// reading saw. The true high-water mark is at least every footprint seen, so the fold answers that, and the
/// answered maximum is never below the current figure of the same reading nor below any maximum answered before.
nonisolated final class AppFootprintHighWater: Sendable {
    /// The largest footprint folded in so far, in bytes.
    private let largest = Atomic<UInt64>(0)

    /// A mark that has seen nothing yet.
    init() {}

    /// Folds one kernel reading into the mark and returns it with the folded maximum.
    func fold(current: UInt64, kernelLifetimeMaximum: UInt64) -> AppFootprintReading {
        let mark = largest.max(Swift.max(current, kernelLifetimeMaximum), ordering: .relaxed).newValue
        return AppFootprintReading(current: current, lifetimeMaximum: mark)
    }
}

/// One reading of the app's physical footprint, in bytes; only `AppFootprintHighWater` makes one, so the maximum is
/// never below the current figure.
nonisolated struct AppFootprintReading: Sendable, Equatable {
    /// The footprint now.
    let current: UInt64
    /// The largest footprint since the process started: the kernel's mark or a footprint a reading saw.
    let lifetimeMaximum: UInt64

    /// A reading of figures `AppFootprintHighWater.fold` has already folded.
    fileprivate init(current: UInt64, lifetimeMaximum: UInt64) {
        self.current = current
        self.lifetimeMaximum = lifetimeMaximum
    }
}

/// Why the footprint could not be read.
nonisolated enum AppFootprintFailure: Error, Sendable, Equatable {
    /// `proc_pid_rusage` failed with this `errno`.
    case unreadable(errno: Int32)
}

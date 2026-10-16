internal import Foundation

/// The test process's own physical footprint, read in-process with `proc_pid_rusage(getpid(), RUSAGE_INFO_V4)`: the
/// measure backbone 9.1's footprint budgets name (`phys_footprint`) and its lifetime maximum, the kernel's
/// high-water mark that no sampling can miss.
///
/// This is the unsafe island of backbone 1.6 for the test harness: the call fills a `rusage_info_v4` through a
/// pointer rebound to `rusage_info_t`. Footprint budgets of in-process workloads (an exit-test child, a test body)
/// read their own process this way, as the host and the app do (`OwnFootprint`, `AppFootprint`), so no tool
/// inspects the test process from outside; the values leave the file as plain byte counts.
///
/// ```swift
/// let reading = try ProcessFootprint.read()      // reading.current, reading.lifetimeMaximum
/// ```
package enum ProcessFootprint {
    /// The footprint now and its maximum over the process's life.
    package static func read() throws(ProcessFootprintFailure) -> ProcessFootprintReading {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            unsafe pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rebound in
                unsafe proc_pid_rusage(getpid(), RUSAGE_INFO_V4, rebound)
            }
        }
        guard status == 0 else {
            throw .unreadable(errno: errno)
        }
        guard info.ri_phys_footprint > 0, info.ri_lifetime_max_phys_footprint >= info.ri_phys_footprint else {
            throw .implausible(current: info.ri_phys_footprint, lifetimeMaximum: info.ri_lifetime_max_phys_footprint)
        }
        return ProcessFootprintReading(current: info.ri_phys_footprint, lifetimeMaximum: info.ri_lifetime_max_phys_footprint)
    }
}

/// One reading of the test process's physical footprint, in bytes.
package struct ProcessFootprintReading: Sendable, Equatable {
    /// The footprint now.
    package let current: UInt64
    /// The largest footprint since the process started.
    package let lifetimeMaximum: UInt64
}

/// Why the footprint could not be read; every failure throws, so a broken reading never passes for a small
/// footprint.
package enum ProcessFootprintFailure: Error, Sendable, Equatable {
    /// `proc_pid_rusage` failed with this `errno`.
    case unreadable(errno: Int32)
    /// The kernel answered a zero footprint, which no running process has, or a lifetime maximum below the
    /// current footprint.
    case implausible(current: UInt64, lifetimeMaximum: UInt64)
}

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

/// Anonymous pages a test maps, writes and unmaps again: a footprint peak the process gives back to the system, so a
/// footprint test can tell the lifetime maximum from the current footprint.
///
/// Memory from the Swift allocator does not serve: the system allocator keeps a freed 128 MiB block in its cache,
/// so the footprint stays at the peak after the free and a reading that answered the current footprint as the
/// lifetime maximum would pass. `munmap` returns the pages at once, so the current footprint drops by about the
/// mapped size while the lifetime maximum keeps it. The mapping is a raw pointer, which is why this lives in the
/// island file.
///
/// ```swift
/// let sample = try TransientPages.touchAndRelease(bytes: 128 << 20)
/// ```
package enum TransientPages {
    /// Maps `bytes` of anonymous memory, writes every byte, reads one back and unmaps the mapping, returning the byte
    /// read so the writes cannot be dropped.
    package static func touchAndRelease(bytes: Int) throws(TransientPagesFailure) -> UInt8 {
        guard bytes > 0 else {
            throw .emptyRequest
        }
        guard let mapping = unsafe mmap(nil, bytes, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0),
              unsafe mapping != MAP_FAILED
        else {
            throw .unmappable(errno: errno)
        }
        unsafe memset(mapping, 1, bytes)
        let sample = unsafe mapping.load(fromByteOffset: bytes / 2, as: UInt8.self)
        guard unsafe munmap(mapping, bytes) == 0 else {
            throw .unreleasable(errno: errno)
        }
        return sample
    }
}

/// Why the transient pages could not be used; every failure throws, so a test never measures a peak that was not
/// made or a release that did not happen.
package enum TransientPagesFailure: Error, Sendable, Equatable {
    /// The request asked for no memory, which raises no peak.
    case emptyRequest
    /// `mmap` failed with this `errno`.
    case unmappable(errno: Int32)
    /// `munmap` failed with this `errno`, so the pages were not given back.
    case unreleasable(errno: Int32)
}

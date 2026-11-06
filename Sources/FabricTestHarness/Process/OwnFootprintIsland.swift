internal import Foundation
internal import Synchronization

/// The test process's own physical footprint, read in-process with `proc_pid_rusage(getpid(), RUSAGE_INFO_V4)`: the
/// measure backbone 9.1's footprint targets name (`phys_footprint`) and its lifetime maximum, the kernel's
/// high-water mark that no sampling can miss, folded with every footprint a reading saw (`ProcessFootprintHighWater`).
///
/// This is the unsafe island of backbone 1.6 for the test harness: the call fills a `rusage_info_v4` through a
/// pointer rebound to `rusage_info_t`. The footprint figures of in-process report workloads (an exit-test child, a
/// test body of a `*ReportTests` suite, which never fails on a number: docs/TESTING.md rule 3) read their own
/// process this way, as the host and the app do (`OwnFootprint`, `AppFootprint`), so no tool inspects the test
/// process from outside; the values leave the file as plain byte counts.
///
/// ```swift
/// let reading = try ProcessFootprint.read()      // reading.current, reading.lifetimeMaximum
/// ```
package enum ProcessFootprint {
    /// The high-water mark of every reading this process takes, so the maximum it answers never falls below a
    /// footprint an earlier reading saw.
    package static let highWater = ProcessFootprintHighWater()

    /// The footprint now and its maximum over the process's life, folded into `highWater`: the kernel call goes
    /// through `ProcessFootprintHighWater.fold(kernel:)`, the seam whose plausibility check and fold a test drives
    /// with literal figures on a fresh mark; only the kernel call itself needs a real reading, which a report suite
    /// takes (`ProcessFootprintReportTests`).
    package static func read() throws(ProcessFootprintFailure) -> ProcessFootprintReading {
        try highWater.fold(kernel: kernelFigures)
    }

    /// One `proc_pid_rusage` call on this process: the kernel's current footprint and lifetime maximum, unfolded.
    private static func kernelFigures() throws(ProcessFootprintFailure) -> ProcessFootprintHighWater.KernelFigures {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            unsafe pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rebound in
                unsafe proc_pid_rusage(getpid(), RUSAGE_INFO_V4, rebound)
            }
        }
        guard status == 0 else {
            throw .unreadable(errno: errno)
        }
        return ProcessFootprintHighWater.KernelFigures(
            current: info.ri_phys_footprint, lifetimeMaximum: info.ri_lifetime_max_phys_footprint)
    }
}

/// The largest physical footprint the readings of one test process have seen: the kernel's lifetime maximum and
/// every current figure read so far, whichever is larger (PN 4.4).
///
/// The kernel moves `ri_lifetime_max_phys_footprint` after the balance it tracks, so one `rusage_info_v4` can answer a
/// current footprint above the lifetime maximum (by a page under light load, by a few hundred KB with several threads
/// mapping memory), and a peak the kernel never caught up with stays below a footprint a reading saw. The true
/// high-water mark is at least every footprint seen, so the fold answers that, and the answered maximum is never below
/// the current figure of the same reading nor below any maximum answered before.
package final class ProcessFootprintHighWater: Sendable {
    /// The largest footprint folded in so far, in bytes.
    private let largest = Atomic<UInt64>(0)

    /// The two figures one kernel reading answers, before any fold: a type rather than a tuple (PLAN section 0), so
    /// the seam's kernel closure names what each figure is.
    package struct KernelFigures: Sendable, Equatable {
        /// The footprint now, in bytes.
        package let current: UInt64
        /// The kernel's own lifetime maximum, in bytes, which may lag `current` (see the type's comment).
        package let lifetimeMaximum: UInt64

        /// The figures of one kernel reading.
        package init(current: UInt64, lifetimeMaximum: UInt64) {
            self.current = current
            self.lifetimeMaximum = lifetimeMaximum
        }
    }

    /// A mark that has seen nothing yet.
    package init() {}

    /// Takes one kernel reading from `kernel`, refuses an implausible one and folds it into this mark.
    ///
    /// `ProcessFootprint.read()` passes the `proc_pid_rusage` call and the process's mark; a test passes literal
    /// figures and a fresh mark, so the check and the fold are proved without a real reading gating anything
    /// (docs/TESTING.md rule 3).
    package func fold(
        kernel: () throws(ProcessFootprintFailure) -> KernelFigures
    ) throws(ProcessFootprintFailure) -> ProcessFootprintReading {
        let figures = try kernel()
        guard figures.current > 0 else {
            throw .implausible(current: figures.current, lifetimeMaximum: figures.lifetimeMaximum)
        }
        return fold(current: figures.current, kernelLifetimeMaximum: figures.lifetimeMaximum)
    }

    /// Folds one kernel reading into the mark and returns it with the folded maximum.
    package func fold(current: UInt64, kernelLifetimeMaximum: UInt64) -> ProcessFootprintReading {
        let mark = largest.max(Swift.max(current, kernelLifetimeMaximum), ordering: .relaxed).newValue
        return ProcessFootprintReading(current: current, lifetimeMaximum: mark)
    }
}

/// One reading of the test process's physical footprint, in bytes; only `ProcessFootprintHighWater` makes one, so the
/// maximum is never below the current figure.
package struct ProcessFootprintReading: Sendable, Equatable {
    /// The footprint now.
    package let current: UInt64
    /// The largest footprint since the process started: the kernel's mark or a footprint a reading saw.
    package let lifetimeMaximum: UInt64

    /// A reading of figures `ProcessFootprintHighWater.fold` has already folded.
    fileprivate init(current: UInt64, lifetimeMaximum: UInt64) {
        self.current = current
        self.lifetimeMaximum = lifetimeMaximum
    }
}

/// Why the footprint could not be read; every failure throws, so a broken reading never passes for a small
/// footprint.
package enum ProcessFootprintFailure: Error, Sendable, Equatable {
    /// `proc_pid_rusage` failed with this `errno`.
    case unreadable(errno: Int32)
    /// The kernel answered a zero footprint, which no running process has. A lifetime maximum below the current
    /// footprint is not implausible: the kernel moves the maximum late, and the fold answers the current figure then.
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

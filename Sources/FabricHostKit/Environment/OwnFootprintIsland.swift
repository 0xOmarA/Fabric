internal import Foundation
internal import Synchronization

/// The host's own physical footprint, read in-process with `proc_pid_rusage(getpid(), RUSAGE_INFO_V4)`: the measure
/// backbone 9.1 names (`phys_footprint`), as the `footprint` control line answers it (PN 4.3; PN-S28c).
///
/// This is the unsafe island of backbone 1.6 for the host: the call fills a `rusage_info_v4` through a pointer rebound
/// to `rusage_info_t` (and `OwnHeap` fills a `malloc_statistics_t` through a pointer). Reading the process's own
/// figure keeps every tool that inspects another process out of the system suites; the values leave the file as plain
/// byte counts, folded by `FootprintHighWater` (PN 4.4).
///
/// ```swift
/// let reading = try OwnFootprint.read()      // reading.current, reading.lifetimeMaximum
/// ```
enum OwnFootprint {
    /// The high-water mark of every reading this process takes, so the maximum it answers never falls below a
    /// footprint an earlier reading saw.
    static let highWater = FootprintHighWater()

    /// The footprint now and its maximum over the process's life, folded into `highWater`: the kernel call goes
    /// through `FootprintHighWater.fold(kernel:)`, the seam whose fold a test drives with literal figures on a fresh
    /// mark.
    static func read() throws(OwnFootprintFailure) -> OwnFootprintReading {
        try highWater.fold(kernel: kernelFigures)
    }

    /// One `proc_pid_rusage` call on this process: the kernel's current footprint and lifetime maximum, unfolded.
    private static func kernelFigures() throws(OwnFootprintFailure) -> FootprintHighWater.KernelFigures {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            unsafe pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rebound in
                unsafe proc_pid_rusage(getpid(), RUSAGE_INFO_V4, rebound)
            }
        }
        guard status == 0 else {
            throw .unreadable(errno: errno)
        }
        return FootprintHighWater.KernelFigures(current: info.ri_phys_footprint, lifetimeMaximum: info.ri_lifetime_max_phys_footprint)
    }
}

/// The largest physical footprint the readings of one process have seen: the kernel's lifetime maximum and every
/// current figure read so far, whichever is larger (PN 4.4).
///
/// The kernel moves `ri_lifetime_max_phys_footprint` after the balance it tracks, so one `rusage_info_v4` can answer a
/// current footprint above the lifetime maximum (by a page under light load, by a few hundred KB with several threads
/// mapping memory), and a peak the kernel never caught up with stays below a footprint a reading saw. The true
/// high-water mark is at least every footprint seen, so the fold answers that, and the answered maximum is never below
/// the current figure of the same reading nor below any maximum answered before.
final class FootprintHighWater: Sendable {
    /// The largest footprint folded in so far, in bytes.
    private let largest = Atomic<UInt64>(0)

    /// The two figures one kernel reading answers, before any fold: a type rather than a tuple (PLAN section 0), so
    /// the seam's kernel closure names what each figure is.
    struct KernelFigures: Sendable, Equatable {
        /// The footprint now, in bytes.
        let current: UInt64
        /// The kernel's own lifetime maximum, in bytes, which may lag `current` (see the type's comment).
        let lifetimeMaximum: UInt64
    }

    /// A mark that has seen nothing yet.
    init() {}

    /// Takes one kernel reading from `kernel` and folds it into this mark.
    ///
    /// `OwnFootprint.read()` passes the `proc_pid_rusage` call and the process's mark, so the host's behaviour is
    /// that of the fold below; a test passes literal figures and a fresh mark, so the process-wide mark the
    /// `footprint` line answers never sees them (docs/TESTING.md rule 3).
    func fold(kernel: () throws(OwnFootprintFailure) -> KernelFigures) throws(OwnFootprintFailure) -> OwnFootprintReading {
        let figures = try kernel()
        return fold(current: figures.current, kernelLifetimeMaximum: figures.lifetimeMaximum)
    }

    /// Folds one kernel reading into the mark and returns it with the folded maximum.
    func fold(current: UInt64, kernelLifetimeMaximum: UInt64) -> OwnFootprintReading {
        let mark = largest.max(Swift.max(current, kernelLifetimeMaximum), ordering: .relaxed).newValue
        return OwnFootprintReading(current: current, lifetimeMaximum: mark)
    }
}

/// One reading of the process's physical footprint, in bytes; only `FootprintHighWater` makes one, so the maximum is
/// never below the current figure.
struct OwnFootprintReading: Sendable, Equatable {
    /// The footprint now.
    let current: UInt64
    /// The largest footprint since the process started: the kernel's mark or a footprint a reading saw.
    let lifetimeMaximum: UInt64

    /// A reading of figures `FootprintHighWater.fold` has already folded.
    fileprivate init(current: UInt64, lifetimeMaximum: UInt64) {
        self.current = current
        self.lifetimeMaximum = lifetimeMaximum
    }
}

/// Why the footprint could not be read.
enum OwnFootprintFailure: Error, Sendable, Equatable {
    /// `proc_pid_rusage` failed with this `errno`.
    case unreadable(errno: Int32)
}

/// The bytes the host's malloc zones hold in live allocations, read in-process with `malloc_zone_statistics` over
/// every zone, as the `footprint` control line answers it (`heapInUse`, PN 4.3; BB CR-W13-14).
///
/// The physical footprint lags growth of the live heap while a zone's free space absorbs it, and keeps a peak the
/// allocator holds on to; the bytes in use follow what the process still references, so a test that drives the host
/// with many control lines can tell memory each line leaves behind from memory the allocator caches.
///
/// ```swift
/// let before = OwnHeap.bytesInUse()
/// ```
enum OwnHeap {
    /// The bytes in use in every malloc zone of this process now.
    static func bytesInUse() -> Int {
        var statistics = malloc_statistics_t()
        unsafe malloc_zone_statistics(nil, &statistics)
        return statistics.size_in_use
    }
}

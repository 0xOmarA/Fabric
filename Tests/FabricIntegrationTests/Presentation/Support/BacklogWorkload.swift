import FabricCore
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import Foundation

/// The running process's footprint high-water mark (`ri_lifetime_max_phys_footprint`), read in-process by
/// `ProcessFootprint` (`proc_pid_rusage` on its own pid), so no tool inspects the test process from outside; every
/// failure throws, so a broken reading never passes for a small footprint.
struct BacklogPeak {
    /// The highest physical footprint the process has had, in bytes.
    func peak() throws(ProcessFootprintFailure) -> UInt64 {
        try ProcessFootprint.read().lifetimeMaximum
    }
}

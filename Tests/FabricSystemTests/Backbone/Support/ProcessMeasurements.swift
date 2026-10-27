import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// A host's physical-footprint high-water mark (the kernel's largest `phys_footprint` of the process since it started,
/// the measure backbone 9.1's footprint budgets name), as the host reads it itself: its `footprint` line answers
/// `ri_lifetime_max_phys_footprint` from `proc_pid_rusage` on its own pid, folded with every current footprint the
/// host has read (`OwnFootprintIsland.swift`, PN 4.4; CR-W13-6), so no tool inspects the host from outside (CR-W12-10
/// did the same for the app). The kernel keeps the mark itself, so a peak that lasts a millisecond is never missed,
/// which a sampler polling the current footprint every half second did (BB-A22's peaks swung by 20 MB between runs);
/// the kernel moves the mark late, by a page or a few hundred KB, which the host's fold covers.
enum FootprintPeak {
    /// The highest physical footprint `host` has had, in bytes; throws when the host cannot answer, answers no mark, or
    /// answers a mark below its current footprint, which the host's fold never does.
    static func of(_ host: SystemHost) async throws(FootprintPeakError) -> Int64 {
        let reading: HostFootprintReading
        do {
            reading = try await host.footprintReading()
        } catch {
            throw .unanswered(String(describing: error))
        }
        guard reading.lifetimeMaximum > 0, reading.lifetimeMaximum >= reading.bytes else {
            throw .implausible(reading)
        }
        return reading.lifetimeMaximum
    }
}

/// Why a footprint peak could not be read.
enum FootprintPeakError: Error {
    /// The host's `footprint` line failed.
    case unanswered(String)
    /// The host answered a mark of zero, or one below its current footprint: a host whose `footprint` line passed the
    /// kernel's late maximum through without the fold.
    case implausible(HostFootprintReading)
}

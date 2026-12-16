internal import FabricCore
internal import Foundation

/// The host's footprint history across all control lines.
let ownFootprint = FootprintReader()

/// The bytes the host's malloc zones hold in live allocations, read in-process with `mstats()`, which sums
/// `malloc_zone_statistics` over every zone and returns the figures by value, as the `footprint` control line answers
/// it (`heapInUse`, PN 4.3; BB CR-W13-14).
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
        mstats().bytes_used
    }
}

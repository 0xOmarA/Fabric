import FabricCore
import FabricJSON
import FabricTestHarness

extension SystemHost {
    /// The host's whole `footprint` line: its footprint now, its lifetime maximum and its live malloc heap.
    func footprintReading() async throws -> HostFootprintReading {
        let line = try await command("footprint")
        return HostFootprintReading(
            bytes: try line.decode(Int64.self, at: "bytes"), lifetimeMaximum: try line.decode(Int64.self, at: "lifetimeMaximum"),
            heapInUse: try line.decode(Int64.self, at: "heapInUse"))
    }
}

/// One answer of a host's `footprint` line (PN 4.3), in bytes.
struct HostFootprintReading: Sendable, Equatable {
    /// The host's `phys_footprint` when it answered.
    let bytes: Int64
    /// The largest `phys_footprint` of the host since it started.
    let lifetimeMaximum: Int64
    /// The bytes the host's malloc zones held in live allocations when it answered (CR-W13-14).
    let heapInUse: Int64
}

package import FabricCore
internal import FabricAPI
internal import FabricJSON
internal import FabricStore
internal import Foundation

/// The rooms of one bootstrap chunk (DC 6.5): every pending room, in priority order (the skeleton's activity order),
/// fetched with one request and applied in that order, so the rooms at the top of the list are complete first.
///
/// One request, because a room-filtered initial sync costs a server the whole account on Synapse: its classic `/sync`
/// builds every joined room's timeline and state and only then drops the rooms the filter does not list (Synapse
/// 1.165, `handlers/sync.py`), so 25-room pages cost 20 whole-account syncs for 500 rooms, one after another, and grew
/// with the square of the account. The size of the answer is bounded where it is applied, not by the request: the
/// response spills to a file above 4 MiB and is applied room by room in the stream's segments and state parts
/// (backbone 2.1, DC 6.4), so a room of 5,000 members (tuwunel sends every member of an encrypted room, D6) is still
/// never one transaction (attack R2-PERFORMANCE-01).
///
/// A chunk of up to `namedRoomLimit` rooms names them in its filter, as a resumed bootstrap's few remaining rooms do;
/// a larger one names none, since a request line naming hundreds of rooms outgrows what proxies accept (nginx's
/// default header buffer is 8 KiB), and the job applies only the chunk's rooms of the answer (`RoomOrdering.chosen`).
package struct BootstrapChunk: Sendable, Equatable {
    /// The most rooms a chunk's request names; a larger chunk asks for every room.
    package static let namedRoomLimit = 25

    /// The chunk's rooms, in priority order.
    package let rooms: [RoomId]

    /// The chunk of every room of `pending` (in priority order).
    package init(choosingFrom pending: [PlannedRoom]) {
        rooms = pending.map(\.room)
    }

    /// The filter of the chunk's request: its rooms when it names them, else every room.
    package var filter: SyncFilter {
        rooms.count <= Self.namedRoomLimit ? .snapshot(rooms) : .everyRoomSnapshot
    }
}

/// The bootstrap job's spill file, `staging/spill/bootstrap.json` (backbone 2.1): one chunk in flight, one fixed name,
/// written whole (to `.partial`, then renamed) before any unit reads it, deleted after the chunk's last unit, and
/// emptied by every acquisition. A chunk whose file vanished re-runs from `pending`, so a chunk never reads another
/// response's bytes (attack R3-PERFORMANCE-07).
struct BootstrapSpill {
    /// The complete file.
    let file: URL
    /// The file being written.
    private let partial: URL
    /// `staging/spill/`, created when missing but never with the account directory (backbone 3.1).
    private let folder: AccountFolder

    /// The size above which a chunk's body spills.
    private let threshold: SpillThreshold

    /// The spill file under `paths`, written for bodies larger than `threshold`.
    init(paths: AccountPaths, threshold: SpillThreshold) {
        file = paths.spillFile(.bootstrap)
        partial = paths.partialSpillFile(.bootstrap)
        folder = paths.spillFolder
        self.threshold = threshold
    }

    /// The body to stream: kept in memory up to the threshold (4 MiB in production), written to the spill file above
    /// it.
    func body(for bytes: JSONBody) throws(BootstrapSpillFailure) -> JSONBody {
        guard case .memory(let memory) = bytes, threshold.exceeded(by: memory.count) else {
            return bytes
        }
        let manager = FileManager.default
        do {
            try folder.create(.standard)
            try Data(memory).write(to: partial)
            if manager.fileExists(atPath: file.path(percentEncoded: false)) {
                try manager.removeItem(at: file)
            }
            try manager.moveItem(at: partial, to: file)
            return .source(try FileByteSource(url: file))
        } catch {
            throw .unwritable
        }
    }

    /// Deletes the file; a file already gone is fine.
    func delete() {
        try? FileManager.default.removeItem(at: file)
        try? FileManager.default.removeItem(at: partial)
    }
}

/// Why the spill file could not be written.
enum BootstrapSpillFailure: Error {
    /// The file system refused it (a full disk).
    case unwritable
}

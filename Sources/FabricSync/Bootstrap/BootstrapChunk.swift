package import FabricCore
internal import FabricAPI
internal import FabricJSON
internal import FabricStore
internal import Foundation

/// The rooms of one bootstrap chunk (DC 6.5): the next pending rooms by priority, up to 25 rooms and 5,000 joined
/// members by the skeleton's `m.joined_member_count` hints, so a chunk of 5,000-member encrypted rooms (tuwunel sends
/// every member of an encrypted room, D6) is never one huge response; a room larger than that is a chunk of its own
/// (attack R2-PERFORMANCE-01). A room without a hint counts as one member.
package struct BootstrapChunk: Sendable, Equatable {
    /// The most rooms in one chunk.
    package static let roomLimit = 25
    /// The most joined members in one chunk, unless a single room exceeds it.
    package static let memberLimit: Int64 = 5_000

    /// The chunk's rooms, in priority order.
    package let rooms: [RoomId]

    /// The chunk of the first rooms of `pending` (in priority order).
    package init(choosingFrom pending: [PlannedRoom]) {
        var rooms: [RoomId] = []
        var members: Int64 = 0
        for planned in pending.prefix(Self.roomLimit) {
            let size = max(planned.joinedCount ?? 1, 1)
            guard rooms.isEmpty || members + size <= Self.memberLimit else {
                break
            }
            rooms.append(planned.room)
            members += size
        }
        self.rooms = rooms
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

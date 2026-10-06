internal import FabricCore
internal import FabricStore
internal import Synchronization

/// The decrypted sessions of the rooms a restore fetched and has not finished (EI 1.27): kept in memory between
/// chunks so a room with thousands of sessions is fetched once and merged in short transactions. Nothing here
/// is durable; a process that dies drops them and the next owner fetches the room again, which merges
/// idempotently.
///
/// A chunk's sessions stay held until a later chunk knows that the chunk's transaction committed. A job's
/// commit runs before the writer's projections and `COMMIT`, either of which can still fail and roll
/// everything back, so the commit only records the counts its writes left in the room's row (`merging`). The
/// next chunk of the room reads the row on its snapshot: the recorded counts mean the transaction committed
/// and the sessions are dropped; any other counts mean it rolled back and the same sessions are merged again.
/// A batch whose merge changed no count (every copy no better than the held one, or without a known sender)
/// left nothing durable, so dropping it either way loses nothing.
///
/// A room whose sessions were all merged keeps an empty entry until its row is no longer pending, so a final
/// chunk that rolled back is retried without fetching the room again. `retain(_:)` drops the rooms the store no
/// longer has pending.
///
/// ```swift
/// held.store(fetched, for: version, room)
/// if let next = held.next(version, room, progress: plan.room.counts, limit: 250) { ... }
/// held.merging(next.taken, of: version, room, leaving: counts)    // in the commit, after its writes
/// ```
final class RestoreHeldCopies: Sendable {
    /// The held rooms per version and room.
    private let rooms = Mutex<[HeldRoomKey: HeldRoom]>([:])

    /// An empty store.
    init() {}

    /// Keeps every fetched session of `room` restored from `version`, replacing anything held for it.
    func store(_ sessions: [RestoredSession], for version: BackupVersion, _ room: RoomNid) {
        rooms.withLock { held in
            held[HeldRoomKey(version: version, room: room)] = HeldRoom(sessions: sessions, merging: nil)
        }
    }

    /// The next sessions of `room`, at most `limit`, with whether the room's sessions end with them; `nil` when the room is not
    /// held, so it must be fetched.
    ///
    /// `progress` is the room's counts on the snapshot this chunk was planned on. When they are the counts the
    /// last chunk's commit recorded, that transaction committed and its sessions are dropped first; otherwise it
    /// rolled back and its sessions are returned again.
    func next(_ version: BackupVersion, _ room: RoomNid, progress: RestoreRoomCounts, limit: Int) -> HeldTake? {
        rooms.withLock { held in
            let key = HeldRoomKey(version: version, room: room)
            guard var entry = held[key] else {
                return nil
            }
            if let merging = entry.merging {
                if merging.leaving == progress {
                    entry.sessions = Array(entry.sessions.dropFirst(merging.count))
                }
                entry.merging = nil
                held[key] = entry
            }
            return HeldTake(taken: Array(entry.sessions.prefix(limit)), position: entry.sessions.count <= limit ? .last : .more)
        }
    }

    /// Records that a chunk's commit merged `sessions` of `room`, leaving `counts` in its row; they are dropped
    /// once the next chunk sees those counts. Nothing is recorded when the held sessions no longer start with
    /// them (replaced or discarded since).
    func merging(_ sessions: [RestoredSession], of version: BackupVersion, _ room: RoomNid, leaving counts: RestoreRoomCounts) {
        rooms.withLock { held in
            let key = HeldRoomKey(version: version, room: room)
            guard var entry = held[key], entry.sessions.prefix(sessions.count).map(\.session) == sessions.map(\.session) else {
                return
            }
            entry.merging = MergingBatch(count: sessions.count, leaving: counts)
            held[key] = entry
        }
    }

    /// The rooms held, so the caller can check which are still pending.
    func heldRooms() -> [HeldRoomKey] {
        rooms.withLock { Array($0.keys) }
    }

    /// Keeps only the held rooms in `keep`.
    func retain(_ keep: Set<HeldRoomKey>) {
        rooms.withLock { held in
            held = held.filter { keep.contains($0.key) }
        }
    }

    /// Drops what is held for `room` (its chunk turned out stale).
    func discard(_ version: BackupVersion, _ room: RoomNid) {
        rooms.withLock { held in
            held[HeldRoomKey(version: version, room: room)] = nil
        }
    }
}

/// What one look at the held sessions returned.
struct HeldTake: Sendable {
    /// The sessions the chunk merges.
    let taken: [RestoredSession]
    /// Whether the room's held sessions end with them.
    let position: BatchPosition
}

/// The key of a held room.
struct HeldRoomKey: Hashable, Sendable {
    /// The version.
    let version: BackupVersion
    /// The room.
    let room: RoomNid
}

/// One held room: the sessions no committed transaction has merged, and the batch a commit merged whose
/// transaction's outcome is not known yet.
private struct HeldRoom: Sendable {
    /// The sessions, in merge order.
    var sessions: [RestoredSession]
    /// The first sessions a commit merged, until the next chunk learns whether it committed.
    var merging: MergingBatch?
}

/// The first sessions of a held room that a commit merged, with the counts the commit left in the room's row.
private struct MergingBatch: Sendable {
    /// How many sessions.
    let count: Int
    /// The row's counts after the commit's writes.
    let leaving: RestoreRoomCounts
}

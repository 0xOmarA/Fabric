internal import FabricCore
internal import FabricStore
internal import Synchronization

/// The decrypted sessions of the room a restore is in the middle of, beyond what one transaction merges
/// (EI 1.27): kept in memory between chunks so a room with thousands of sessions is fetched once and merged in
/// short transactions. Nothing here is durable; a process that dies drops them and the next owner fetches the
/// room again, which merges idempotently.
///
/// ```swift
/// held.store(rest, for: version, room)
/// if let next = held.take(version, room, limit: 250) { ... }
/// ```
final class RestoreHeldCopies: Sendable {
    /// The held sessions per version and room.
    private let rooms = Mutex<[HeldRoomKey: [RestoredSession]]>([:])

    /// An empty store.
    init() {}

    /// Keeps `sessions` of `room` restored from `version`, replacing anything held for it; nothing is kept for an
    /// empty list.
    func store(_ sessions: [RestoredSession], for version: BackupVersion, _ room: RoomNid) {
        rooms.withLock { held in
            held[HeldRoomKey(version: version, room: room)] = sessions.isEmpty ? nil : sessions
        }
    }

    /// The next sessions held for `room`, at most `limit`, with whether they are the last; `nil` when nothing is
    /// held, so the room must be fetched.
    func take(_ version: BackupVersion, _ room: RoomNid, limit: Int) -> HeldTake? {
        rooms.withLock { held in
            let key = HeldRoomKey(version: version, room: room)
            guard let sessions = held[key] else {
                return nil
            }
            let rest = Array(sessions.dropFirst(limit))
            held[key] = rest.isEmpty ? nil : rest
            return HeldTake(taken: Array(sessions.prefix(limit)), finished: rest.isEmpty)
        }
    }

    /// Drops what is held for `room` (its chunk turned out stale).
    func discard(_ version: BackupVersion, _ room: RoomNid) {
        rooms.withLock { held in
            held[HeldRoomKey(version: version, room: room)] = nil
        }
    }
}

/// What one take returned.
struct HeldTake: Sendable {
    /// The sessions taken.
    let taken: [RestoredSession]
    /// Whether nothing is left for the room.
    let finished: Bool
}

/// The key of a held room.
private struct HeldRoomKey: Hashable, Sendable {
    /// The version.
    let version: BackupVersion
    /// The room.
    let room: RoomNid
}

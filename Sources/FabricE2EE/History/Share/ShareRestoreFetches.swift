internal import Foundation
internal import Synchronization

/// The decrypted sessions a history share fetched for its room's restore (EI 1.27, 1.30), held in memory while
/// its `merge` steps take them 250 per transaction, so a room with thousands of sessions is fetched and decrypted
/// once, off the writer, and never merged in one long transaction.
///
/// Each fetch is held under a fresh `ShareFetchID` that the share's payload records with how many of its sessions
/// committed transactions merged. A merge step only reads the held sessions, so a transaction that rolls back
/// leaves the payload's count and the held sessions as they were and the next attempt merges the same batch.
/// Nothing here is durable: a process that dies, or another owner resuming the share, finds no sessions under the
/// recorded ID and fetches the room again, which merges idempotently. The store belongs to the kind instance, so
/// a runtime torn down at a handover drops whatever it held.
///
/// ```swift
/// let id = fetches.store(sessions)                      // runRemote(.restore), off the writer
/// let held = fetches.sessions(id)                       // each merge step
/// fetches.release(id)                                   // the step that merged the last batch
/// ```
final class ShareRestoreFetches: Sendable {
    /// The held fetches by ID.
    private let held = Mutex<[ShareFetchID: [RestoredSession]]>([:])

    /// An empty store.
    init() {}

    /// Holds `sessions`, sorted in merge order, under a new ID.
    func store(_ sessions: [RestoredSession]) -> ShareFetchID {
        let id = ShareFetchID(uuid: UUID())
        held.withLock { $0[id] = sessions }
        return id
    }

    /// The sessions held under `id`, or `nil` when this process holds none (restarted, or another owner fetched).
    func sessions(_ id: ShareFetchID) -> [RestoredSession]? {
        held.withLock { $0[id] }
    }

    /// Drops the sessions held under `id`: their restore finished or no longer applies.
    func release(_ id: ShareFetchID) {
        held.withLock { $0[id] = nil }
    }
}

/// The ID one fetch of a history share's restore is held under, recorded in the share's payload.
package struct ShareFetchID: Sendable, Hashable {
    /// The random value.
    let uuid: UUID

    /// Its text in the payload.
    var text: String { uuid.uuidString }

    /// An ID from a random value.
    init(uuid: UUID) {
        self.uuid = uuid
    }

    /// Parses the payload's text; `nil` when it is not a UUID.
    init?(text: String) {
        guard let uuid = UUID(uuidString: text) else {
            return nil
        }
        self.uuid = uuid
    }
}

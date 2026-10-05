package import FabricCore
package import FabricJSON
package import FabricStore
internal import os

/// A projection whose rebuild of one room runs as a sequence of bounded transactions (DC 6.9 `rebuild`,
/// "chunked under 50 ms with the epoch check"; attack R1-P6), so a room of 20,000 members or events is never
/// recomputed in one transaction.
///
/// `sync.repairRoom` calls `rebuildChunk` once per transaction, checking the room's `room_epoch` before each
/// call, and persists the returned cursor in its payload (`RebuildProgress`), so a crash, kill or handover
/// between two chunks resumes at the next one. A projection that does not conform is rebuilt by one
/// `rebuild(.room(id))` transaction, which is correct only while its whole-room rebuild is bounded on its own.
///
/// A conforming projection keeps these rules:
/// - `.start` begins a rebuild from nothing; it is also what a repair passes after an abandoned rebuild of the
///   room (a stale epoch, a cursor this build cannot decode), so it never trusts rows an earlier chunk wrote.
/// - Each chunk recomputes from primary data the keys after its cursor, with the same per-key formulas `apply`
///   uses, upserts them, and stops at the first key boundary after `budget` is spent; it always makes progress
///   (at least one key), so a slow store never loops.
/// - The chunk that writes the last key also deletes the room's stored rows that this rebuild did not write
///   (rows written before its first chunk), and returns `.finished`.
/// - Commits between two chunks run `apply`, which recomputes the keys they touch with the same formulas, so
///   the rows already rewritten stay equal to a rebuild and the rows after the cursor are rewritten anyway.
///
/// ```swift
/// let budget = RoomRebuildBudget(lasting: RoomRebuildBudget.chunkTime)
/// switch try projection.rebuildChunk(of: room, from: .start, within: budget, in: &txn) {
/// case .more(let cursor): progress = .resume(cursor)      // the next transaction continues here
/// case .finished: progress = nil                          // the next projection follows
/// }
/// ```
package protocol ChunkedRoomRebuild: Projection {
    /// Where a rebuild of a room stands between two chunks, persisted in the repair's payload.
    associatedtype RebuildCursor: JSONCodable & Hashable

    /// Rebuilds the next keys of `room` after `position` until `budget` is spent, in the caller's transaction.
    func rebuildChunk(
        of room: RoomId, from position: RoomRebuildPosition<RebuildCursor>, within budget: RoomRebuildBudget,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) -> RoomRebuildChunk<RebuildCursor>
}

/// Where the next chunk of a room's rebuild starts.
package enum RoomRebuildPosition<Cursor: Sendable & Hashable>: Sendable, Hashable {
    /// No chunk of this rebuild has committed.
    case start
    /// The chunks before this cursor have committed.
    case resume(Cursor)
}

/// The persisted forms `["start"]` and `["resume", cursor]`.
extension RoomRebuildPosition: JSONDecodable, JSONEncodable where Cursor: JSONCodable {
    /// Decodes the tagged form.
    package init(json: JSONView) throws(JSONDecodingError) {
        let tagged = try TaggedJSON(json, rule: "roomRebuildPosition")
        switch (tagged.tag, tagged.parts.first, tagged.parts.count) {
        case ("start", _, 0): self = .start
        case ("resume", .some(let cursor), 1): self = .resume(try Cursor(json: cursor))
        default: throw tagged.unknown()
        }
    }

    /// Encodes the tagged form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .start: ["start"]
        case .resume(let cursor): ["resume", cursor.jsonValue()]
        }
    }
}

/// What one chunk of a room's rebuild did.
package enum RoomRebuildChunk<Cursor: Sendable & Hashable>: Sendable, Hashable {
    /// Keys after this cursor remain.
    case more(Cursor)
    /// The last key is written and the rows this rebuild did not write are gone.
    case finished
}

/// The time one rebuild chunk may spend on its own work, measured from the chunk's start.
///
/// It is half of the 50 ms transaction bound of DC 6.9, so the commit and the projection pass that follow the
/// chunk in the same transaction fit in the rest (the same split as `SnapshotChunkLimits.standard`).
package struct RoomRebuildBudget: Sendable {
    /// The instant after which the chunk stops at its next key boundary.
    private let deadline: ContinuousClock.Instant

    /// A budget of `time` from now.
    package init(lasting time: Duration) {
        deadline = ContinuousClock.now.advanced(by: time)
    }

    /// Whether the chunk should stop at its next key boundary.
    package var isSpent: Bool {
        ContinuousClock.now >= deadline
    }

    /// The budget of one chunk of a repair's `rebuild` step.
    static let chunkTime: Duration = .milliseconds(25)
}

/// Runs one transaction of a repair's `rebuild` step for one projection (DC 6.9).
enum RoomRebuildRun {
    /// Rebuilds the next chunk of `room` for `projection` from `progress` and returns where the step stands
    /// after it: the same projection at its new cursor, or the next projection once this one finished. A
    /// projection that is not a `ChunkedRoomRebuild` rebuilds the room in this one transaction.
    static func chunk(of projection: any Projection, room: RoomId, from progress: RebuildProgress, in txn: inout WriteTransaction)
        throws(StoreFailure) -> RebuildProgress
    {
        guard let chunked = projection as? any ChunkedRoomRebuild else {
            try projection.rebuild(.room(room), in: &txn)
            return progress.nextProjection()
        }
        return try chunkedStep(of: chunked, room: room, from: progress, in: &txn)
    }

    /// One chunk of a chunked projection (its own name, so the call above opens the existential rather than
    /// resolving to the non-generic overload); a stored cursor this build cannot decode (only a Fabric bug
    /// writes one) restarts the projection's rebuild at `.start`, which is always correct.
    private static func chunkedStep<Chunked: ChunkedRoomRebuild>(
        of projection: Chunked, room: RoomId, from progress: RebuildProgress, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> RebuildProgress {
        let position: RoomRebuildPosition<Chunked.RebuildCursor> =
            switch progress.position {
            case .start: .start
            case .resume(let stored): cursor(Chunked.RebuildCursor.self, from: stored, of: Chunked.name).map { .resume($0) } ?? .start
            }
        let budget = RoomRebuildBudget(lasting: RoomRebuildBudget.chunkTime)
        return switch try projection.rebuildChunk(of: room, from: position, within: budget, in: &txn) {
        case .more(let cursor): progress.resumed(at: cursor.jsonValue())
        case .finished: progress.nextProjection()
        }
    }

    /// Decodes a stored cursor, logging one that does not decode.
    private static func cursor<Cursor: JSONDecodable>(_ type: Cursor.Type, from stored: JSONValue, of projection: ProjectionName)
        -> Cursor?
    {
        do {
            return try Cursor(json: try JSONDocument.parse(stored.encoded()).root)
        } catch {
            Log.sync.fault("rebuild cursor of \(projection.rawValue, privacy: .public) does not decode; the rebuild restarts")
            return nil
        }
    }
}

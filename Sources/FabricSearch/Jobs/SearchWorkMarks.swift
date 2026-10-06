internal import FabricCore
internal import FabricStore

/// One `job_mark` item of the `searchIndex` job, stored as a tag byte followed by big-endian integers, so a
/// chunk that stops early replaces its mark with the next position and resumes there after a restart.
enum SearchWorkMark: Sendable, Equatable {
    /// Compare a room's candidate events with their documents, from this position.
    case reconcile(RoomNid, step: ReconcileStep)
    /// Recompute one user's people-directory row.
    case person(UserNid)
    /// Recompute the people-directory rows of a room's members whose integer is above `after` (from the first
    /// member when nil).
    case roomPeople(RoomNid, after: UserNid?)
    /// Recompute the room-directory rows of the known rooms whose integer is above `after` (from the first room
    /// when nil), after a directory rebuild emptied them.
    case directoryRooms(after: RoomNid?)

    /// The mark of stored bytes; nil for bytes this build does not write.
    init?(item: [UInt8]) {
        guard let tag = item.first else {
            return nil
        }
        let numbers = MarkBytes.integers(Array(item.dropFirst()))
        switch (tag, numbers.count) {
        case (1, 3):
            guard let room = try? RoomNid(numbers[0]), let type = Int(exactly: numbers[1]) else {
                return nil
            }
            self = .reconcile(room, step: ReconcileStep(typeIndex: type, after: numbers[2]))
        case (2, 1):
            guard let user = try? UserNid(numbers[0]) else {
                return nil
            }
            self = .person(user)
        case (3, 2):
            guard let room = try? RoomNid(numbers[0]) else {
                return nil
            }
            self = .roomPeople(room, after: try? UserNid(numbers[1]))
        case (4, 1):
            self = .directoryRooms(after: try? RoomNid(numbers[0]))
        default:
            return nil
        }
    }

    /// The stored bytes.
    var item: [UInt8] {
        switch self {
        case .reconcile(let room, let step):
            [1] + MarkBytes.bytes([room.value, Int64(step.typeIndex), step.after])
        case .person(let user):
            [2] + MarkBytes.bytes([user.value])
        case .roomPeople(let room, let after):
            [3] + MarkBytes.bytes([room.value, after?.value ?? 0])
        case .directoryRooms(let after):
            [4] + MarkBytes.bytes([after?.value ?? 0])
        }
    }

    /// The FTS5 tables the mark's work writes, so damage met there requests the rebuild of those tables only.
    var rebuildTarget: SearchRebuildTarget {
        switch self {
        case .reconcile: .messageIndex
        case .person, .roomPeople, .directoryRooms: .directories
        }
    }
}

/// Where a room reconcile stands: which candidate type it walks, and the last event integer done.
struct ReconcileStep: Sendable, Equatable {
    /// The index into `RoomReconcile.types`.
    let typeIndex: Int
    /// The largest event integer already reconciled for that type (0 before the first).
    let after: Int64

    /// The first step.
    static let start = ReconcileStep(typeIndex: 0, after: 0)
}

/// Big-endian encoding of a mark's integers.
enum MarkBytes {
    /// Eight bytes per integer.
    static func bytes(_ values: [Int64]) -> [UInt8] {
        values.flatMap { value in (0..<8).reversed().map { UInt8(truncatingIfNeeded: value >> (Int64($0) * 8)) } }
    }

    /// The integers of whole eight-byte groups.
    static func integers(_ bytes: [UInt8]) -> [Int64] {
        stride(from: 0, to: bytes.count - bytes.count % 8, by: 8).map { start in
            bytes[start..<(start + 8)].reduce(Int64(0)) { ($0 << 8) | Int64($1) }
        }
    }
}

/// Compares a room's candidate events with their index rows in chunks (after a relations rebuild changed
/// effective content at room scope): an event whose rows do not match its classification is re-queued as
/// `search_pending(retry)` or written directly when it needs no tokens.
struct RoomReconcile {
    /// The candidate outer types, walked one after another through `event_room_type`.
    static let types = ["m.room.encrypted", "m.room.message", "m.sticker", "m.poll.start", "org.matrix.msc3381.poll.start"]
    /// Events per chunk.
    static let eventsPerChunk = 200

    /// The classifier.
    let classifier: SearchClassifier
    /// The clock reading that bounds document timestamps.
    let receiveLimit: ServerInstant

    /// Reconciles the next chunk of `room` from `step`; returns the next step, or nil when the room is done.
    func chunk(_ room: RoomNid, from step: ReconcileStep, in txn: inout WriteTransaction) throws(StoreFailure) -> ReconcileStep? {
        guard step.typeIndex < Self.types.count else {
            return nil
        }
        let events = try txn.query(
            RoomEventsByTypeQuery.page, Parameters(room, Self.types[step.typeIndex], step.after, Int64(Self.eventsPerChunk)))
        var deltas: [RoomNid: CoverageCounts] = [:]
        for event in events {
            let old = try StoredStanding.read(event, in: txn)
            let classification = try classifier.classify(event, in: txn)
            guard Self.differs(old, classification) else {
                continue
            }
            try IndexTransition(event: event, container: room, old: old, fullText: .intact).apply(
                classification, decision: .deferred(.retry), receiveLimit: receiveLimit, deltas: &deltas, in: &txn)
        }
        try CoverageUpdate.apply(deltas.filter { !$0.value.isZero }, reachRooms: [], in: &txn)
        if events.count == Self.eventsPerChunk, let last = events.last {
            return ReconcileStep(typeIndex: step.typeIndex, after: last.value)
        }
        return step.typeIndex + 1 < Self.types.count ? ReconcileStep(typeIndex: step.typeIndex + 1, after: 0) : nil
    }

    /// Whether the stored rows disagree with the classification: another standing, or a document of another
    /// content version.
    static func differs(_ old: StoredStanding, _ classification: SearchClassification) -> Bool {
        guard old.standing == classification.standing else {
            return true
        }
        guard case .document(let document, _) = old, let counted = classification.counted else {
            return false
        }
        return document.version != counted.version
    }
}

/// A room's events of one type, by integer.
enum RoomEventsByTypeQuery: StoreQuery {
    /// One page.
    case page

    /// room, type, the integer to continue after, the page size.
    typealias Bindings = Parameters<RoomNid, String, Int64, Int64>
    /// The events.
    typealias Row = EventNid

    /// The SQL; `event_room_type` holds `(room_nid, type, event_nid)`, so this is a range seek.
    var sql: StaticString {
        "SELECT event_nid FROM event WHERE room_nid = ? AND type = ? AND event_nid > ? ORDER BY event_nid LIMIT ?"
    }
    /// The sync module's tables.
    var module: SchemaModuleID { .sync }
}

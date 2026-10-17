internal import FabricCore
internal import FabricStore

/// One item of a sequence as the scope walk reads it (`MainItemsNewestQuery`, `ThreadEventsNewestQuery`).
struct ScopeItemRow: Sendable, SQLRowDecodable {
    /// The item's key in the sequence.
    let key: OrderKey
    /// The commit that inserted the item; equal to the pending commit for items placed by this transaction.
    let insertedCommit: Int64
    /// What the item is.
    let content: ScopeItemContent

    /// Decodes `order_key, kind, gap_id, inserted_commit` and the event columns of an event item, `decode` last.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        key = try row.orderKey(0)
        insertedCommit = try row.int64(3)
        switch try row.code(ItemKind.self, 1) {
        case .gap:
            content = .gap(try row.gapID(2))
        case .boundary:
            content = .boundary
        case .event:
            let thread: EventThreadPlacement =
                switch try row.optionalInt64(10).map({ code throws(StoreFailure) in try Self.assignment(code, row: row) }) {
                case .some(let placement): placement
                case .none: .main
                }
            content = .event(
                ScopeEvent(
                    nid: try row.eventNid(4), key: key, sender: try UserNid(row: row, column: 5), type: try row.text(6),
                    category: try row.int64(7) == 0 ? .message : .state, redaction: try row.code(RedactionState.self, 8),
                    raw: try row.blob(9), thread: thread, decode: try row.code(DecodeOutcome.self, 12)))
        }
    }

    /// The placement an `event_thread.thread` code gives; an unresolved event counts in main until its
    /// thread is known (spec: events not in a thread belong to the main timeline).
    private static func assignment(_ code: Int64, row: borrowing RowCursor) throws(StoreFailure) -> EventThreadPlacement {
        guard let kind = ThreadAssignmentKind(rawValue: code) else {
            throw row.failure(10, .unknownCode(code))
        }
        switch kind {
        case .main, .unresolved: return .main
        case .thread: return .thread(root: try row.eventNid(11))
        }
    }
}

/// What a sequence item is.
enum ScopeItemContent: Sendable {
    /// A placed event.
    case event(ScopeEvent)
    /// A gap.
    case gap(GapID)
    /// A room-start or visibility boundary.
    case boundary
}

/// One placed event with the columns classification and the read-position terms need.
struct ScopeEvent: Sendable {
    /// The event.
    let nid: EventNid
    /// Its key in the main sequence.
    let key: OrderKey
    /// The sender.
    let sender: UserNid
    /// The outer type.
    let type: String
    /// Message or state.
    let category: StoredEventCategory
    /// Whether the stored bytes are the redacted form.
    let redaction: RedactionState
    /// The stored bytes.
    let raw: [UInt8]
    /// Which timeline the event belongs to.
    let thread: EventThreadPlacement
    /// How far the stored event decoded: a malformed one is kept inert (DC 6.4 "Item isolation"), so it never counts.
    let decode: DecodeOutcome

    /// The timeline scope the event counts in.
    var scope: TimelineScope {
        switch thread {
        case .main: .main
        case .thread(let root): .thread(root: root)
        }
    }
}

/// Which timeline an event belongs to, from `event_thread` (DC 8.5).
enum EventThreadPlacement: Sendable, Equatable {
    /// The main timeline (assigned main, unresolved, or not assigned yet).
    case main
    /// A thread.
    case thread(root: EventNid)
}

/// One gap of a sequence with its key.
struct GapKeyRow: Sendable, SQLRowDecodable {
    /// The gap.
    let gap: GapID
    /// Its key.
    let key: OrderKey

    /// Decodes `gap_id, order_key`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        gap = try row.gapID(0)
        key = try row.orderKey(1)
    }
}

/// One of the user's own read receipts with its resolved position.
struct OwnReceiptKeyRow: Sendable, SQLRowDecodable {
    /// The receipt's thread.
    let thread: ReceiptScope
    /// The greatest placed key the receipt has named, when one is placed.
    let resolved: OrderKey?

    /// Decodes `thread, thread_root_nid, resolved_key`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        thread = try ReceiptScope(code: try row.code(ReceiptThread.self, 0), root: try row.int64(1), row: row)
        resolved = try row.optionalBlob(2).map { bytes throws(StoreFailure) in
            do {
                return try OrderKey(bytes: bytes)
            } catch {
                throw row.failure(2, .outOfRange)
            }
        }
    }
}

/// The slot of an event.
struct EventSlotRow: Sendable, SQLRowDecodable {
    /// The sequence.
    let sequence: SequenceID
    /// The key.
    let key: OrderKey
    /// The commit that inserted it.
    let insertedCommit: Int64

    /// Decodes `sequence_id, order_key, inserted_commit`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        sequence = try row.sequenceID(0)
        key = try row.orderKey(1)
        insertedCommit = try row.int64(2)
    }
}

/// The room metadata counts read.
struct UnreadRoomMetaRow: Sendable, SQLRowDecodable {
    /// The user's own membership.
    let membership: OwnMembership
    /// The room's bootstrap state.
    let bootstrap: RoomBootstrap

    /// Decodes `own_membership, bootstrap`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        membership = try row.code(OwnMembership.self, 0)
        bootstrap = try row.code(RoomBootstrap.self, 1)
    }
}

/// The relation target of an event.
struct RelationParentRow: Sendable, SQLRowDecodable {
    /// The target.
    let target: EventNid
    /// The commit that first stored the target, when it is stored.
    let targetFirstCommit: Int64?

    /// Decodes `target_nid, first_commit`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        target = try row.eventNid(0)
        targetFirstCommit = try row.optionalInt64(1)
    }
}

/// Interned users read from a column.
extension UserNid {
    /// The user nid in `column`; a non-positive value is `corruptRow(.outOfRange)`.
    init(row: borrowing RowCursor, column: Int32) throws(StoreFailure) {
        let raw = try row.int64(column)
        do {
            try self.init(raw)
        } catch {
            throw row.failure(column, .outOfRange)
        }
    }
}

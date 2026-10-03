internal import FabricCore
internal import FabricStore

/// One valid annotation of a target, as the aggregate formula reads it (DC 8.4).
struct AnnotationInput: Sendable, Equatable {
    /// The annotation event.
    let relating: EventNid
    /// Its sender.
    let sender: UserNid
    /// Its key.
    let key: AnnotationKey
    /// The commit that stored it.
    let firstCommit: Int64
}

/// One valid replacement of an original, as edit selection reads it (DC 8.3, D20).
struct ReplacementInput: Sendable, Equatable {
    /// The replacement event.
    let relating: EventNid
    /// Its `origin_server_ts`.
    let orderTimestamp: Int64
    /// Its event ID, the tie-break.
    let id: EventId
}

/// One valid thread reply of a root, before its main-sequence slot is looked up (DC 8.5).
struct ThreadReplyRow: Sendable, Equatable {
    /// The reply.
    let relating: EventNid
    /// Its room.
    let room: RoomNid
    /// Its sender.
    let sender: UserNid
    /// The commit that stored it.
    let firstCommit: Int64
}

/// One thread reply with its slot in the room's main sequence, when placed there.
struct ThreadReplyInput: Sendable, Equatable {
    /// The reply.
    let reply: ThreadReplyRow
    /// Its slot in the main sequence.
    let mainPosition: MainPosition
}

/// Whether an event is placed in its room's main sequence.
enum MainPosition: Sendable, Equatable {
    /// Placed, at this `OrderKey` (compared by bytes).
    case placed([UInt8])
    /// Not in the main sequence (unplaced, or in an island).
    case notPlaced
}

/// One outgoing reaction or edit row whose target is a stored event (DC 3.4 `outgoing`).
struct OutgoingRelationRow: Sendable, Equatable {
    /// The item's transaction ID.
    let transaction: TransactionId
    /// Its room.
    let room: RoomNid
    /// Reaction or edit (the query reads only these kinds).
    let kind: OutgoingKind
    /// The target event.
    let target: EventNid
    /// The sealed plaintext content.
    let content: SealedBlob
    /// Queue order.
    let laneSequence: Int64
    /// The commit that recorded the item.
    let createdCommit: Int64
}

extension AnnotationInput: SQLRowDecodable {
    /// Decodes `relating_nid, sender_nid, key, key_norm, first_commit`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        relating = try RelationColumns.event(row, 0)
        sender = try RelationColumns.user(row, 1)
        key = AnnotationKey(sent: try row.text(2), normalized: try row.text(3))
        firstCommit = try row.int64(4)
    }
}

extension ReplacementInput: SQLRowDecodable {
    /// Decodes `relating_nid, order_ts, event_id`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        relating = try RelationColumns.event(row, 0)
        orderTimestamp = try row.int64(1)
        let text = try row.text(2)
        guard let id = try? EventId(text) else {
            throw row.failure(2, .outOfRange)
        }
        self.id = id
    }
}

extension ThreadReplyRow: SQLRowDecodable {
    /// Decodes `relating_nid, room_nid, sender_nid, first_commit`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        relating = try RelationColumns.event(row, 0)
        room = try RelationColumns.room(row, 1)
        sender = try RelationColumns.user(row, 2)
        firstCommit = try row.int64(3)
    }
}

extension OutgoingRelationRow: SQLRowDecodable {
    /// Decodes `txn_id, room_nid, kind, target_event_nid, content, lane_seq, created_commit`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let text = try row.text(0)
        guard let transaction = try? TransactionId(text) else {
            throw row.failure(0, .outOfRange)
        }
        self.transaction = transaction
        room = try RelationColumns.room(row, 1)
        kind = try row.code(OutgoingKind.self, 2)
        target = try RelationColumns.event(row, 3)
        content = try row.sealed(4)
        laneSequence = try row.int64(5)
        createdCommit = try row.int64(6)
    }
}

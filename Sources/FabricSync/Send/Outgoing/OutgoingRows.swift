package import FabricCore
package import FabricJSON
package import FabricStore
internal import FabricWork

/// The writes and reads of `outgoing` rows (DC 3.4, 12.3): the local echo and send state of room-scoped intents.
///
/// Every write marks `outgoing` at the room, and at `.event(room, target)` when the row relates to a stored event,
/// so the relations index recomputes the target's provisional contributions (CR-W2-8) and the room summary its
/// send-queue state. The content column holds the sealed plaintext content (`OutgoingContentSealing`); it is the
/// one copy of the content, which an edit rewrites in place while no request bytes are frozen (DC 12.7) and which
/// the freezing step reads inside its own transaction.
///
/// ```swift
/// try OutgoingRows.insert(new, in: &txn)
/// try OutgoingRows.setPhase(.waiting(.keyShares), of: record, in: &txn)
/// ```
package enum OutgoingRows {
    /// Inserts the row of a new item; an item whose transaction ID already has a row is left alone (a command
    /// imported twice never writes twice, and the transaction ID is the row's identity for life).
    static func insert(_ new: NewOutgoing, in txn: inout WriteTransaction) throws(StoreFailure) {
        let room = try txn.intern(new.room)
        let target = try OutgoingTargetColumns(new.target, room: room, in: &txn)
        let thread: EventNid? =
            switch new.thread {
            case .main: nil
            case .thread(let root): try txn.intern(root, receivedIn: room).nid
            }
        let sealed = try txn.seal(
            new.content.jsonValue().encoded(), column: OutgoingContentSealing.column, rowKey: OutgoingContentSealing.rowKey(new.transaction))
        try txn.execute(
            OutgoingInsert.insert,
            OutgoingInsertBindings(
                transaction: new.transaction, intent: new.intent, room: room, laneSequence: new.laneSequence, kind: new.kind,
                target: target, thread: thread, content: sealed),
            effect: marks(room: new.room, target: new.target.storedEvent))
    }

    /// The row of `transaction` in a snapshot or inside the writer's transaction.
    package static func record<Store: RelationsReading & ~Copyable>(of transaction: TransactionId, in store: borrowing Store)
        throws(StoreFailure) -> OutgoingLookup
    {
        guard let row = try store.query(OutgoingRecordQuery.byTransaction, transaction.rawValue).first else {
            return .noRow
        }
        return .found(try row.record(in: store))
    }

    /// The plaintext content of a row.
    package static func content<Store: RelationsReading & ~Copyable>(of record: OutgoingRecord, in store: borrowing Store)
        throws(StoreFailure) -> JSONObject
    {
        try decodeContent(
            store.unseal(record.sealedContent, column: OutgoingContentSealing.column, rowKey: OutgoingContentSealing.rowKey(record.transaction)))
    }

    /// Writes a new phase; `sent` also records the event the server returned.
    static func setPhase(_ phase: OutgoingPhase, of record: OutgoingRecord, in txn: inout WriteTransaction) throws(StoreFailure) {
        let columns = PhaseColumns(phase)
        let event: EventNid? = try columns.event.map { id throws(StoreFailure) in try txn.intern(id, receivedIn: record.roomNid).nid }
        try txn.execute(
            OutgoingPhaseUpdate.byTransaction,
            Parameters(columns.code, columns.progress, columns.detail, event, record.transaction.rawValue),
            effect: marks(room: record.room, target: record.target.storedEvent))
    }

    /// Rewrites the content of an item whose request bytes are not frozen (DC 12.7).
    static func rewriteContent(_ content: JSONObject, of record: OutgoingRecord, in txn: inout WriteTransaction) throws(StoreFailure) {
        let sealed = try txn.seal(
            content.jsonValue().encoded(), column: OutgoingContentSealing.column, rowKey: OutgoingContentSealing.rowKey(record.transaction))
        try txn.execute(
            OutgoingContentUpdate.byTransaction, Parameters(sealed, record.transaction.rawValue),
            effect: marks(room: record.room, target: record.target.storedEvent))
    }

    /// Deletes a row (cancel, or reconciliation with its placed event).
    static func delete(_ record: OutgoingRecord, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(
            OutgoingDelete.byTransaction, record.transaction.rawValue, effect: marks(room: record.room, target: record.target.storedEvent))
    }

    /// Points every item that relates to the pending item `target` at the event it became, so their echoes
    /// count as provisional contributions to that event (DC 8.1, 12.2); each item's relation names the event from
    /// then on, so the relations index reads a complete relation (a reaction's annotation needs its `event_id`).
    static func resolvePendingTargets(of target: TransactionId, to event: EventId, room: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        let nid = try txn.intern(room)
        let eventNid = try txn.intern(event, receivedIn: nid).nid
        for row in try txn.query(OutgoingDependentsQuery.ofPending, target.rawValue) {
            let record = try row.record(in: txn)
            try rewriteContent(RelationFill.apply(try content(of: record, in: txn), target: .event(event)), of: record, in: &txn)
        }
        try txn.execute(
            OutgoingTargetResolve.pending, Parameters(eventNid, target.rawValue),
            effect: .changes([.outgoing: [.room(room), .event(room, event)]]))
    }

    /// The marks of a write to a row of `room` that relates to `target`.
    static func marks(room: RoomId, target: EventId?) -> StatementEffect {
        var scopes: Set<DirtyScope> = [.room(room)]
        if let target {
            scopes.insert(.event(room, target))
        }
        return .changes([.outgoing: scopes])
    }

    /// Decodes stored content bytes into an object.
    private static func decodeContent(_ bytes: [UInt8]) throws(StoreFailure) -> JSONObject {
        guard let document = try? JSONDocument.parse(bytes), case .object(let object) = try? document.root.value() else {
            throw .corruptRow(RowLocation(module: .sync, column: "outgoing.content", defect: .undecodableJSON))
        }
        return object
    }
}

/// A new outgoing row.
struct NewOutgoing: Sendable {
    /// The item's identity for life.
    let transaction: TransactionId
    /// The intent that sends it.
    let intent: IntentID
    /// The room.
    let room: RoomId
    /// Its position in the room's queue (the intent's lane position).
    let laneSequence: Int64
    /// What it sends.
    let kind: OutgoingKind
    /// What it relates to.
    let target: SendTarget
    /// The thread it is sent into.
    let thread: SendThread
    /// The plaintext content.
    let content: JSONObject
}

/// One stored outgoing row.
package struct OutgoingRecord: Sendable, Equatable {
    /// The item's identity.
    package let transaction: TransactionId
    /// The intent that sends it.
    package let intent: IntentID
    /// The room.
    package let room: RoomId
    /// The room's integer.
    package let roomNid: RoomNid
    /// Queue position.
    package let laneSequence: Int64
    /// What it sends.
    package let kind: OutgoingKind
    /// What it relates to.
    package let target: SendTarget
    /// The thread it was sent into.
    package let thread: SendThread
    /// The sealed content.
    let sealedContent: SealedBlob
    /// The phase.
    package let phase: OutgoingPhase
    /// The commit that created it.
    package let createdCommit: Int64
}

/// Whether a transaction ID has an outgoing row (backbone 5.5: absence is an answer, not an optional).
package enum OutgoingLookup: Sendable, Equatable {
    /// The row.
    case found(OutgoingRecord)
    /// No row: never created, cancelled, or reconciled with its placed event.
    case noRow
}

/// The target columns of a new row.
struct OutgoingTargetColumns: Sendable {
    /// `target_kind`.
    let kind: RelationTargetKind
    /// `target_event_nid`.
    let event: EventNid?
    /// `target_txn`.
    let pending: String?

    /// The columns of `target` in the room `room`.
    init(_ target: SendTarget, room: RoomNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        switch target {
        case .none:
            kind = .none
            event = nil
            pending = nil
        case .event(let id):
            kind = .event
            event = try txn.intern(id, receivedIn: room).nid
            pending = nil
        case .pending(let transaction):
            kind = .pendingTxn
            event = nil
            pending = transaction.rawValue
        }
    }
}

/// The parameters of `OutgoingInsert`.
struct OutgoingInsertBindings: SQLBindable {
    /// `txn_id`.
    let transaction: TransactionId
    /// `intent_id`.
    let intent: IntentID
    /// `room_nid`.
    let room: RoomNid
    /// `lane_seq`.
    let laneSequence: Int64
    /// `kind`.
    let kind: OutgoingKind
    /// The target columns.
    let target: OutgoingTargetColumns
    /// `thread_root_nid`.
    let thread: EventNid?
    /// `content`.
    let content: SealedBlob

    /// Binds the ten parameters in column order.
    func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        try Parameters(transaction.rawValue, intent.bytes, room, laneSequence, kind).bind(to: &cursor)
        try Parameters(target.kind, target.event, target.pending, thread, content).bind(to: &cursor)
    }
}

package import FabricCore
package import FabricStore

/// Raises receipts and the fully-read marker whose events a merge placed in main (DC 7.3 step 5, 11.1).
///
/// Every caller of `TimelineMerge.apply` calls this in the same transaction, right after the merge, so a
/// receipt that named an unplaced event takes effect in the transaction that places it, before any projection
/// (the counts, the ledger) reads the room. The user's own read receipts and the marker mark `receipts`;
/// other users' rows are raised by one statement over the room's receipts and mark `othersReceipts`.
///
/// ```swift
/// let outcome = try TimelineMerge.apply(batch, at: .liveEnd, evidence: evidence, in: &txn)
/// try ReceiptResolution.resolve(after: outcome, room: batch.room, account: account, in: &txn)
/// ```
package enum ReceiptResolution {
    /// Resolves the receipts naming events `outcome` placed in main.
    package static func resolve(after outcome: MergeOutcome, room: RoomId, account: UserId, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        guard case .applied(let report) = outcome, !report.placedInMain.isEmpty, case .interned(let roomNid) = try txn.lookup(room),
            let main = try txn.query(MainSequenceQuery.ofRoom, roomNid).first?.sequence
        else {
            return
        }
        let placed = Dictionary(report.placedInMain.map { ($0.event, $0.order) }, uniquingKeysWith: { first, _ in first })
        switch try txn.lookup(account) {
        case .interned(let own):
            try resolveOwn(placed, room: room, roomNid: roomNid, own: own, in: &txn)
            try txn.execute(
                OthersReceiptsResolve.exceptUser, Parameters(roomNid, main, own), effect: .changes([.othersReceipts: [.room(room)]]))
        case .notInterned:
            try txn.execute(AllReceiptsResolve.everyone, Parameters(roomNid, main), effect: .changes([.othersReceipts: [.room(room)]]))
        }
        if let marker = try txn.query(FullyReadQuery.ofRoom, roomNid).first, let key = placed[marker.event],
            marker.resolved.map({ $0 < key }) ?? true
        {
            try txn.execute(FullyReadResolve.ofRoom, Parameters(key.bytes, roomNid), effect: .changes([.receipts: [.room(room)]]))
        }
    }

    /// Raises the user's own rows whose events were placed, marking `receipts` for read receipts.
    private static func resolveOwn(
        _ placed: [EventNid: OrderKey], room: RoomId, roomNid: RoomNid, own: UserNid, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        for row in try txn.query(UserReceiptsQuery.ofRoom, Parameters(roomNid, own)) {
            guard let key = placed[row.event], row.resolved.map({ $0 < key }) ?? true else {
                continue
            }
            let effect: StatementEffect =
                switch StoredReceiptKind(raw: row.rawType).movesReadPosition {
                case .movesPosition: .changes([.receipts: [.room(room)]])
                case .positionNeutral: .changes([.othersReceipts: [.room(room)]])
                }
            try txn.execute(
                ReceiptResolve.byKey, Parameters(key.bytes, roomNid, own, row.rawType, row.scope.code, row.scope.rootValue), effect: effect)
        }
    }
}

/// Writes the local value of the room's `m.marked_unread` flag (U13): set by the user's command, cleared by an
/// own unthreaded receipt.
enum MarkedUnreadEcho {
    /// Clears the flag when it is set, and records that the clear is only local (DC 11.3): it publishes nothing, so
    /// the server may still hold `unread: true` until a reset is published or the server's document arrives.
    static func clear(room: RoomId, nid: RoomNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard try MarkedUnreadFlag.read(room: nid, in: txn) == .yes else {
            return
        }
        try store(.no, room: room, nid: nid, in: &txn)
        try txn.execute(MarkedUnreadClearStatement.record, nid, effect: .bookkeeping)
    }

    /// Writes the flag a command sets; the intent the command ensures publishes it, so the value is the account's.
    static func write(_ flag: MarkedUnread, from: EventId? = nil, room: RoomId, nid: RoomNid, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        try store(flag, from: from, room: room, nid: nid, in: &txn)
        try settle(nid, in: &txn)
    }

    /// Forgets a local clear once the local value is the account's again: the server's document was stored, or an
    /// intent publishes the local value.
    static func settle(_ nid: RoomNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(MarkedUnreadClearStatement.forget, nid, effect: .bookkeeping)
    }

    /// Writes the flag as room account data, with the message the room is unread from when there is one, marking
    /// `accountData` at the room.
    private static func store(_ flag: MarkedUnread, from: EventId? = nil, room: RoomId, nid: RoomNid, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        let content = MarkedUnreadDocument.content(flag, from: from)
        try txn.execute(
            AccountDataUpsert.roomDocument, Parameters(nid.value, AccountDataTypes.markedUnread, content),
            effect: .changes([.accountData: [.room(room)]]))
    }
}

/// Whether the room's local `m.marked_unread` flag can be taken as the account's (DC 11.5): the import of
/// `setMarkedUnread` is a no-op only for a flag the account already holds, so the reset PN submits on every room
/// opening (PN 1.11.3) costs a request only when the server may still say the room is marked unread.
///
/// The local flag is the server's document (sync writes it as received) or a value a `sync.publishMarker` intent
/// publishes (the command's echo), except after DC 11.3's local clear: an own unthreaded receipt, sent or received,
/// that clears a set flag publishes nothing, so the server may still hold `unread: true` (a mark-read elsewhere by a
/// client that never resets the flag). The clear records its room in `marked_unread_clear`, and every write that
/// makes the local value the account's again forgets it, so only a `no` written by the clear itself is distrusted:
/// a receipt that cleared nothing, or one the same batch's server document follows, costs no request.
enum MarkedUnreadStanding: Sendable, Equatable {
    /// The account holds this value, or an intent publishes it.
    case agreed(MarkedUnread)
    /// The flag reads `no` only because an own unthreaded receipt cleared it locally.
    case clearedLocally

    /// The standing of `room`'s flag.
    static func read(room: RoomNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> MarkedUnreadStanding {
        let flag = try MarkedUnreadFlag.read(room: room, in: txn)
        guard flag == .no, try txn.query(MarkedUnreadClearQuery.ofRoom, room).first != nil else {
            return .agreed(flag)
        }
        return .clearedLocally
    }
}

/// Records and forgets a room's local clear of its `m.marked_unread` flag.
enum MarkedUnreadClearStatement: StoreStatement {
    /// Records the clear.
    case record
    /// Forgets it.
    case forget

    /// The room.
    typealias Bindings = RoomNid

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .record: "INSERT INTO marked_unread_clear (room_nid) VALUES (?1) ON CONFLICT (room_nid) DO NOTHING"
        case .forget: "DELETE FROM marked_unread_clear WHERE room_nid = ?1"
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per own receipt, per marked-unread command and per stored `m.marked_unread` document.
    var heat: StatementHeat { .hot }
}

/// Reads whether a room's `m.marked_unread` flag was cleared only locally; one row when it was.
enum MarkedUnreadClearQuery: StoreQuery {
    /// For one room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The room, echoed.
    typealias Row = RoomNid

    /// The SQL.
    var sql: StaticString { "SELECT room_nid FROM marked_unread_clear WHERE room_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per marked-unread command (each room opening).
    var heat: StatementHeat { .hot }
}

/// Writes one room account-data document.
enum AccountDataUpsert: StoreStatement {
    /// A room document, decoded as valid (Fabric wrote it).
    case roomDocument

    /// Room, type, content bytes.
    typealias Bindings = Parameters<Int64, String, [UInt8]>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO account_data (scope, room_nid, type, content, decode, updated_commit)
        VALUES (2, ?1, ?2, ?3, 1, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        ON CONFLICT (scope, room_nid, type) DO UPDATE SET
          content = excluded.content, decode = excluded.decode, updated_commit = excluded.updated_commit
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per flag change.
    var heat: StatementHeat { .hot }
}

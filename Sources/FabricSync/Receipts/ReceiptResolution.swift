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
    /// Clears the flag when it is set.
    static func clear(room: RoomId, nid: RoomNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard try MarkedUnreadFlag.read(room: nid, in: txn) == .yes else {
            return
        }
        try write(.no, room: room, nid: nid, in: &txn)
    }

    /// Writes the flag as room account data, marking `accountData` at the room.
    static func write(_ flag: MarkedUnread, room: RoomId, nid: RoomNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        let content: [UInt8] =
            switch flag {
            case .yes: Array("{\"unread\":true}".utf8)
            case .no: Array("{\"unread\":false}".utf8)
            }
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
/// clears the flag in the receipt's own transaction without publishing anything, so the server may still hold
/// `unread: true` (a mark-read elsewhere by a client that never resets the flag). A local `no` written in or before
/// the transaction of the newest own unthreaded read receipt is therefore not trusted; one written after it is.
/// Receipt and account-data rows are never deleted, so the comparison cannot lose a clear.
enum MarkedUnreadStanding: Sendable, Equatable {
    /// The account holds this value, or an intent publishes it.
    case agreed(MarkedUnread)
    /// The flag reads `no` only because an own unthreaded receipt may have cleared it locally.
    case clearedLocally

    /// The standing of `room`'s flag for `account`'s store.
    static func read(room: RoomNid, account: UserId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> MarkedUnreadStanding {
        let flag = try MarkedUnreadFlag.read(room: room, in: txn)
        guard flag == .no, case .interned(let own) = try txn.lookup(account),
            let order = try txn.query(
                MarkedUnreadOrderQuery.ofRoom,
                Parameters(
                    room, own, FabricStore.ReceiptThread.unthreaded, FabricStore.ReceiptType.read, FabricStore.ReceiptType.readPrivate,
                    AccountDataScopeKind.room, AccountDataTypes.markedUnread)
            ).first
        else {
            return .agreed(flag)
        }
        switch order {
        case .newerThanOwnUnthreadedReceipts: return .agreed(flag)
        case .notNewerThanAnOwnUnthreadedReceipt: return .clearedLocally
        }
    }
}

/// When the room's `m.marked_unread` row was last written, relative to the user's own unthreaded read receipts.
enum MarkedUnreadWriteOrder: Sendable, Equatable, SQLRowDecodable {
    /// In a later transaction than every own unthreaded read receipt (or there is none).
    case newerThanOwnUnthreadedReceipts
    /// In the transaction of an own unthreaded read receipt, or before it.
    case notNewerThanAnOwnUnthreadedReceipt

    /// Decodes column 0, SQL's `EXISTS` over the receipts written in or after the flag's transaction.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        self = try row.int64(0) == 0 ? .newerThanOwnUnthreadedReceipts : .notNewerThanAnOwnUnthreadedReceipt
    }
}

/// Reads whether the room's `m.marked_unread` row is newer than the user's own unthreaded read receipts; no row
/// when the room has no `m.marked_unread` document.
enum MarkedUnreadOrderQuery: StoreQuery {
    /// For one room.
    case ofRoom

    /// Room, own user, the unthreaded code, the two read-receipt types, the room scope, the type name.
    typealias Bindings = Parameters<
        RoomNid, UserNid, FabricStore.ReceiptThread, FabricStore.ReceiptType, FabricStore.ReceiptType, AccountDataScopeKind, String
    >
    /// The order.
    typealias Row = MarkedUnreadWriteOrder

    /// The SQL.
    var sql: StaticString {
        """
        SELECT EXISTS (
          SELECT 1 FROM receipt AS r
          WHERE r.room_nid = ?1 AND r.user_nid = ?2 AND r.thread = ?3 AND r.receipt_type IN (?4, ?5)
            AND r.updated_commit >= a.updated_commit
        )
        FROM account_data AS a WHERE a.scope = ?6 AND a.room_nid = ?1 AND a.type = ?7
        """
    }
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

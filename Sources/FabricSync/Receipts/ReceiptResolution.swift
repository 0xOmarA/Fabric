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

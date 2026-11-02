internal import FabricCore
internal import FabricStore

/// The stored timeline rows of a room that take a live-end append as a delta (DC 11.4): adding the new events'
/// classifications to them gives exactly what counting the scope again from its read position would.
///
/// A row whose only uncertainty is the cap or undecryptable events always does. The two flags whose truth a recount
/// re-derives are checked without finding the read position again, so the check never reads the room's unread run:
/// - `gap`: the row keeps the oldest gap of main after its position (`UnreadRow.firstGap`). Appends add gaps only
///   after every position, so the flag still holds exactly while that gap is still in main (one seek); a row whose gap
///   was closed, or that a build before the gap bits wrote, is counted again.
/// - `ownReceiptUnknown`: the flag holds while the room's bootstrap chunk is pending (an own receipt row arriving
///   marks `receipts`, which counts every row again). The main row of a confirmed unencrypted room the server sent
///   counts for is floored by them (U1), and a floored tally plus an event is not the floor of the tally plus the
///   event, so the main row of a room with server counts is counted again whatever the room's encryption is now: the
///   row may have been floored while the room was unencrypted, and a room the same transaction makes encrypted (or
///   unknown, by an invalid `m.room.encryption`) marks only its state.
enum AddableRows {
    /// The scopes of `rows` that take a live-end append as a delta.
    static func scopes(of rows: [TimelineScope: UnreadRow], room: RoomNid, in txn: borrowing WriteTransaction) throws(StoreFailure)
        -> Set<TimelineScope>
    {
        var addable = Set<TimelineScope>()
        var gapsInMain: [GapID: Bool] = [:]
        var receiptFacts: UnknownReceiptFacts?
        for (scope, row) in rows {
            if row.flags.contains(.gap) {
                guard let gap = row.firstGap else {
                    continue
                }
                let inMain: Bool
                if let known = gapsInMain[gap] {
                    inMain = known
                } else {
                    inMain = !(try txn.query(MainGapPresenceQuery.byID, Parameters(gap, room)).isEmpty)
                    gapsInMain[gap] = inMain
                }
                guard inMain else {
                    continue
                }
            }
            if row.flags.contains(.ownReceiptUnknown) {
                let facts: UnknownReceiptFacts
                if let known = receiptFacts {
                    facts = known
                } else {
                    facts = try UnknownReceiptFacts.read(room: room, in: txn)
                    receiptFacts = facts
                }
                guard facts.bootstrap == .pending, scope != .main || !facts.serverCounts else {
                    continue
                }
            }
            addable.insert(scope)
        }
        return addable
    }
}

/// What decides whether a row with an unloaded own receipt keeps its counts under an append.
private struct UnknownReceiptFacts {
    /// The room's bootstrap state.
    let bootstrap: RoomBootstrap
    /// Whether the server sent counts for the room, so its main row may be floored by them (`RoomCounter.floor`, U1).
    /// Read whatever the room's encryption is now, since the row may have been stored while it was unencrypted; the
    /// stored counts are never cleared once sent, so a room without them has never had a floored row.
    let serverCounts: Bool

    /// Reads them for `room`.
    static func read(room: RoomNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> UnknownReceiptFacts {
        let hint = try txn.query(UnreadServerHintQuery.ofRoom, room).first
        return UnknownReceiptFacts(
            bootstrap: try txn.query(UnreadRoomMetaQuery.ofRoom, room).first?.bootstrap ?? .notNeeded,
            serverCounts: hint.map { $0.notifications != nil || $0.highlights != nil } ?? false)
    }
}

/// Whether a gap is still an item of a room's main sequence.
enum MainGapPresenceQuery: StoreQuery {
    /// By gap and room.
    case byID

    /// The gap and the room.
    typealias Bindings = Parameters<GapID, RoomNid>
    /// The gap's key.
    typealias Row = [UInt8]

    /// The SQL; one seek of `timeline_item_gap` and one of the sequence's row. `ti.gap_id IS NOT NULL` lets SQLite use
    /// the partial index without reading the bound value, so the statement is never re-prepared at rebinding.
    var sql: StaticString {
        """
        SELECT ti.order_key FROM timeline_item AS ti JOIN timeline_sequence AS s ON s.sequence_id = ti.sequence_id
        WHERE ti.gap_id = ?1 AND ti.gap_id IS NOT NULL AND s.room_nid = ?2 AND s.role = 1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per row with a gap of a room whose timeline changed.
    var heat: StatementHeat { .hot }
}

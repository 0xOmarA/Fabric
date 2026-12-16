package import FabricCore
package import FabricStore

/// After the search file is rebuilt (or lost and created empty), the account store's `search_kept` rows it cannot
/// match to a record go (DC 3.6 "search_kept", decision 2b of 2026-11-17): a kept row vouches for a record whose event
/// row eviction deleted; a rebuild reads the store's events, so it cannot bring such a record back, and the row would
/// otherwise cost its 45 bytes for ever while no hit can show through it.
///
/// The work goes conversation by conversation, a bounded chunk of keys per store transaction: the caller reads, from
/// the rebuilt file, the keys of the records of the conversation (`recordedKeys`), then calls `step` until it reports
/// the conversation done, then moves to the next (`nextRoom`). A kept row whose key a record of the file has stays;
/// with a fresh empty file every row goes.
///
/// ```swift
/// var room = try SearchKeptReconciliation.nextRoom(after: nil, in: snapshot)
/// let recorded = try SearchKeptReconciliation.recordedKeys(of: roomId, in: fileTxn)
/// var cursor: [UInt8]? = nil
/// repeat { (cursor, _) = try SearchKeptReconciliation.step(room, recorded: recorded, after: cursor, limit: 500, in: &txn) } while cursor != nil
/// ```
package enum SearchKeptReconciliation {
    /// The first conversation with kept rows after `room` (all of them from nil), through `search_kept_room`.
    package static func nextRoom(after room: RoomNid?, in txn: borrowing WriteTransaction) throws(StoreFailure) -> RoomNid? {
        guard let raw = try txn.query(KeptRoomQuery.after, room.map { $0.value } ?? 0).first else {
            return nil
        }
        do {
            return try RoomNid(raw)
        } catch {
            return nil
        }
    }

    /// The `search_kept` keys of the records `room` has in the search file (`SearchModule.keptKey(of:)` of each event).
    package static func recordedKeys<Transaction: SearchFileTransaction & ~Copyable>(
        of room: RoomId, in txn: borrowing Transaction
    ) throws(StoreFailure) -> Set<[UInt8]> {
        var keys = Set<[UInt8]>()
        var after: Int64 = -1
        while true {
            let rows = try txn.query(RoomRecordEventsQuery.ofRoom, Parameters(room, after, SearchFileWriter.removalChunk))
            guard let last = rows.last else {
                return keys
            }
            for row in rows {
                if let event = try? EventId(row.event) {
                    keys.insert(SearchModule.keptKey(of: event))
                }
            }
            after = last.key
        }
    }

    /// Deletes, among at most `limit` kept rows of `room` after `cursor`, those whose key is not in `recorded`; returns
    /// where the next step starts (nil when the conversation is done) and how many rows went.
    package static func step(
        _ room: RoomNid, recorded: Set<[UInt8]>, after cursor: [UInt8]?, limit: Int, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> (next: [UInt8]?, deleted: Int) {
        let keys = try txn.query(KeptKeysQuery.ofRoom, Parameters(room, cursor ?? [], Int64(limit)))
        var deleted = 0
        for key in keys where !recorded.contains(key) {
            try txn.execute(KeptDelete.byKey, key, effect: .bookkeeping)
            deleted += 1
        }
        return (keys.count == limit ? keys.last : nil, deleted)
    }
}

/// The next conversation with kept rows.
enum KeptRoomQuery {
    /// After a room's integer.
    /// Binds the integer.
    /// Through `search_kept_room`.
    static let after: some StoreQuery<Int64, Int64> = SearchModule.query(
        "SELECT room_nid FROM search_kept WHERE room_nid > ? ORDER BY room_nid LIMIT 1"
    )
}

/// A chunk of one conversation's kept keys in key order.
enum KeptKeysQuery {
    /// After a key.
    /// Binds the room, the last key seen, the limit.
    /// Through `search_kept_room` (whose entries carry the primary key in order).
    static let ofRoom: some StoreQuery<Parameters<RoomNid, [UInt8], Int64>, [UInt8]> = SearchModule.query(
        "SELECT event_key FROM search_kept WHERE room_nid = ? AND event_key > ? ORDER BY event_key LIMIT ?"
    )
}

/// Deletes one kept row.
enum KeptDelete {
    /// Binds the key.
    static let byKey: some StoreStatement<[UInt8]> = SearchModule.statement("DELETE FROM search_kept WHERE event_key = ?")
}

/// One record's key and event as the reconciliation reads them.
struct RecordEventRow: SQLRowDecodable, Sendable {
    /// `doc_id`.
    let key: Int64
    /// `event_id`.
    let event: String

    /// Decodes `doc_id, event_id`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        key = try row.int64(0)
        event = try row.text(1)
    }
}

/// A chunk of one conversation's records in key order.
enum RoomRecordEventsQuery {
    /// After a key.
    /// Binds the room, the last key seen, the limit.
    /// Through `search_record_room`.
    static let ofRoom: some StoreQuery<Parameters<RoomId, Int64, Int64>, RecordEventRow> = SearchFileModule.query(
        "SELECT doc_id, event_id FROM search_record WHERE room_id = ? AND doc_id > ? ORDER BY doc_id LIMIT ?"
    )
}

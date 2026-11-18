internal import CryptoKit
package import FabricCore

/// The writes and reads of `search_kept` (DC 3.6 "search_kept"): the store's own word on a searchable message whose
/// event row is gone. Declared here, beside the table, because its writers live in FabricSearch (eviction, the search
/// projection), FabricSync (redactions, edits) and the runtime (forgotten rooms), which cannot all import each other;
/// every row is keyed by the event ID alone (`SearchModule.keptKey(of:)`), so none of them needs an interned number.
///
/// ```swift
/// try SearchKeptRows.keep(event, room: roomNid, version: document.version, in: &txn)   // eviction, in its chunk
/// try SearchKeptRows.forget(target, in: &txn)                                          // a redaction of it
/// ```
package enum SearchKeptRows {
    /// Records that `event` of `room` stays searchable at `version` (its full content version; the first 16 bytes are
    /// kept) after its event row goes: eviction, in the chunk that deletes the event, and the history batch path.
    /// `notInFile` instead records a message eviction took before the search file held it.
    package static func keep(
        _ event: EventId, room: RoomNid, version: [UInt8], state: SearchKeptState = .current, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        try txn.execute(
            SearchKeptKeep.keep,
            Parameters(SearchModule.keptKey(of: event), room, SearchModule.keptVersion(version), state.rawValue),
            effect: .bookkeeping)
    }

    /// How many messages of `room` eviction took before the search file held them (`notInFile` rows): history of the
    /// conversation that search cannot reach until pages bring it back.
    package static func unreachableCount(of room: RoomNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Int {
        Int(clamping: try snapshot.query(SearchKeptUnreachable.count, room).first ?? 0)
    }

    /// The conversations with a coverage gap: at least one `notInFile` row. The gate never counts such a
    /// conversation as covered by the search file (search-spec-proposal.md#the-search-engine-contract).
    package static func gapRooms(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [RoomNid] {
        try snapshot.query(SearchKeptGapRooms.all, NoBindings())
    }

    /// Whether `room` has a coverage gap; one seek of `search_kept_room`.
    package static func hasGap(_ room: RoomNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        try !snapshot.query(SearchKeptGapRoom.first, room).isEmpty
    }

    /// Deletes `event`'s row, if any: a redaction of it, or the event stored again (its row vouches again).
    package static func forget(_ event: EventId, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(SearchKeptForget.forget, SearchModule.keptKey(of: event), effect: .bookkeeping)
    }

    /// Marks `event`'s row, if any, as replaced by the edit `edit`: its version becomes the edit's
    /// (`editVersion(of:)`), so a record at the original's version is no longer vouched for until the writer indexes
    /// the edit's text under that version.
    package static func replace(_ event: EventId, byEdit edit: EventId, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(
            SearchKeptReplace.replace,
            Parameters(editVersion(of: edit), SearchKeptState.replaced.rawValue, SearchModule.keptKey(of: event)),
            effect: .bookkeeping)
    }

    /// Marks `event`'s row current at `version` once the writer indexed the text the row's version stands for (an
    /// edit's new content under `editVersion(of:)`); a row at another version is left as it is, so a newer edit that
    /// arrived meanwhile stays `replaced`.
    package static func confirm(_ event: EventId, version: [UInt8], in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(
            SearchKeptConfirm.confirm,
            Parameters(SearchKeptState.current.rawValue, SearchModule.keptKey(of: event), SearchModule.keptVersion(version)),
            effect: .bookkeeping)
    }

    /// Deletes at most `limit` rows of `room` (a forgotten room, or one the person may no longer read), returning how
    /// many went; the caller asks again while it returns `limit`.
    package static func deleteRows(of room: RoomNid, limit: Int, in txn: inout WriteTransaction) throws(StoreFailure) -> Int {
        let keys = try txn.query(SearchKeptRoomKeys.keys, Parameters(room, Int64(limit)))
        for key in keys {
            try txn.execute(SearchKeptForget.forget, key.key, effect: .bookkeeping)
        }
        return keys.count
    }

    /// The row of `event`, if any.
    package static func fact(of event: EventId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> SearchKeptFact? {
        try snapshot.query(SearchKeptFactQuery.byKey, SearchModule.keptKey(of: event)).first
    }

    /// The row of `event`, if any, in a write transaction.
    package static func fact(of event: EventId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> SearchKeptFact? {
        try txn.query(SearchKeptFactQuery.byKey, SearchModule.keptKey(of: event)).first
    }

    /// The version an evicted original takes when the edit `edit` replaces it: the first 16 bytes of SHA-256 of
    /// `"edit:"` and the edit's event ID. The writer indexes the edit's new content under the same value.
    package static func editVersion(of edit: EventId) -> [UInt8] {
        Array(SHA256.hash(data: Array("edit:\(edit.rawValue)".utf8)).prefix(16))
    }
}

/// One `search_kept` row as read.
package struct SearchKeptFact: SQLRowDecodable, Sendable, Equatable {
    /// The message's conversation.
    package let room: RoomNid
    /// The version search may show, 16 bytes.
    package let version: [UInt8]
    /// Whether an edit of the evicted original replaced it.
    package let state: SearchKeptState

    /// Decodes `room_nid, content_version, state`; an unknown state or a non-positive room is `corruptRow`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        let rawRoom = try row.int64(0)
        version = try row.blob(1)
        let rawState = try row.int64(2)
        guard let state = SearchKeptState(rawValue: rawState) else {
            throw row.failure(2, .outOfRange)
        }
        self.state = state
        do {
            room = try RoomNid(rawRoom)
        } catch {
            throw row.failure(0, .outOfRange)
        }
    }
}

/// A key of `search_kept` as read.
private struct SearchKeptKeyRow: SQLRowDecodable, Sendable {
    /// The key.
    let key: [UInt8]

    /// Decodes `event_key`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        key = try row.blob(0)
    }
}

/// Inserts or overwrites a row.
private enum SearchKeptKeep: StoreStatement {
    /// The statement.
    case keep

    /// Key, room, version, state.
    typealias Bindings = Parameters<[UInt8], RoomNid, [UInt8], Int64>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO search_kept (event_key, room_nid, content_version, state) VALUES (?1, ?2, ?3, ?4)
        ON CONFLICT (event_key) DO UPDATE
        SET room_nid = excluded.room_nid, content_version = excluded.content_version, state = excluded.state
        """
    }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// Deletes a row by key.
private enum SearchKeptForget: StoreStatement {
    /// The statement.
    case forget

    /// The key.
    typealias Bindings = [UInt8]

    /// The SQL.
    var sql: StaticString { "DELETE FROM search_kept WHERE event_key = ?1" }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// Sets the version and state of an existing row.
private enum SearchKeptReplace: StoreStatement {
    /// The statement.
    case replace

    /// Version, state, key.
    typealias Bindings = Parameters<[UInt8], Int64, [UInt8]>

    /// The SQL.
    var sql: StaticString { "UPDATE search_kept SET content_version = ?1, state = ?2 WHERE event_key = ?3" }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// Marks a row current when its version is the one indexed.
private enum SearchKeptConfirm: StoreStatement {
    /// The statement.
    case confirm

    /// State, key, version.
    typealias Bindings = Parameters<Int64, [UInt8], [UInt8]>

    /// The SQL.
    var sql: StaticString { "UPDATE search_kept SET state = ?1 WHERE event_key = ?2 AND content_version = ?3" }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// One row by key.
private enum SearchKeptFactQuery: StoreQuery {
    /// The query.
    case byKey

    /// The key.
    typealias Bindings = [UInt8]
    /// The row.
    typealias Row = SearchKeptFact

    /// The SQL.
    var sql: StaticString { "SELECT room_nid, content_version, state FROM search_kept WHERE event_key = ?1" }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// Up to a limit of a room's keys.
private enum SearchKeptRoomKeys: StoreQuery {
    /// The query.
    case keys

    /// Room, limit.
    typealias Bindings = Parameters<RoomNid, Int64>
    /// The row.
    typealias Row = SearchKeptKeyRow

    /// The SQL.
    var sql: StaticString { "SELECT event_key FROM search_kept WHERE room_nid = ?1 LIMIT ?2" }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// Counts a room's `notInFile` rows.
enum SearchKeptUnreachable: StoreQuery {
    /// One room.
    case count

    /// The room.
    typealias Bindings = RoomNid
    /// The count.
    typealias Row = Int64

    /// The SQL; a range of `search_kept_room`.
    var sql: StaticString { "SELECT count(*) FROM search_kept WHERE room_nid = ?1 AND state = 3" }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// Every conversation with a `notInFile` row, in room order; read once per account-wide question, not per message.
enum SearchKeptGapRooms: StoreQuery {
    /// Every such conversation.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// A room.
    typealias Row = RoomNid

    /// The SQL.
    var sql: StaticString { "SELECT DISTINCT room_nid FROM search_kept WHERE state = 3 ORDER BY room_nid" }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// One conversation's first `notInFile` row, if any.
enum SearchKeptGapRoom: StoreQuery {
    /// One room.
    case first

    /// The room.
    typealias Bindings = RoomNid
    /// The room again.
    typealias Row = RoomNid

    /// The SQL; a seek of `search_kept_room`.
    var sql: StaticString { "SELECT room_nid FROM search_kept WHERE room_nid = ?1 AND state = 3 LIMIT 1" }
    /// `search`.
    var module: SchemaModuleID { .search }
}

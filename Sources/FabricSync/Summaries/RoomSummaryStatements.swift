internal import FabricCore
internal import FabricStore

// The statements over `room_summary` (DC 3.5): one row per known room, read and written through its primary
// key. Only the summary projection and its scan job write them (backbone 2.3).

/// The stored summary row of one room (hot).
enum StoredRoomSummaryQuery: StoreQuery {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The row.
    typealias Row = StoredSummaryRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT room_nid, display_name, name_source, avatar_mxc, kind, directness, encryption, latest_kind,
               latest_event_nid, latest_txn, preview_text, preview_state, bump_commit, bump_ts, send_queue, tags,
               predecessor_nid, successor_nid, health
        FROM room_summary WHERE room_nid = ?
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per summarised room.
    var heat: StatementHeat { .hot }
}

/// Writes or replaces a summary row (hot).
enum SummaryUpsert: StoreStatement {
    /// The upsert.
    case row

    /// Every column in table order.
    typealias Bindings = Parameters<
        RoomNid, [UInt8], NameSource, String?, RoomKind, Directness, EncryptionDisplay, LatestKind, EventNid?, String?,
        [UInt8]?, PreviewState, Int64, Int64, SendQueueState, [UInt8], RoomNid?, RoomNid?, SummaryHealth
    >

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO room_summary (room_nid, display_name, name_source, avatar_mxc, kind, directness, encryption,
                                  latest_kind, latest_event_nid, latest_txn, preview_text, preview_state, bump_commit,
                                  bump_ts, send_queue, tags, predecessor_nid, successor_nid, health)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT (room_nid) DO UPDATE SET
          display_name = excluded.display_name, name_source = excluded.name_source, avatar_mxc = excluded.avatar_mxc,
          kind = excluded.kind, directness = excluded.directness, encryption = excluded.encryption,
          latest_kind = excluded.latest_kind, latest_event_nid = excluded.latest_event_nid,
          latest_txn = excluded.latest_txn, preview_text = excluded.preview_text,
          preview_state = excluded.preview_state, bump_commit = excluded.bump_commit, bump_ts = excluded.bump_ts,
          send_queue = excluded.send_queue, tags = excluded.tags, predecessor_nid = excluded.predecessor_nid,
          successor_nid = excluded.successor_nid, health = excluded.health
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per changed summary.
    var heat: StatementHeat { .hot }
}

/// Deletes a room's summary row (a room the store no longer knows).
enum SummaryDelete: StoreStatement {
    /// The delete.
    case row

    /// The room.
    typealias Bindings = RoomNid

    /// The SQL.
    var sql: StaticString { "DELETE FROM room_summary WHERE room_nid = ?" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One `room_summary` row as stored, before the preview is opened.
struct StoredSummaryRow: Sendable, SQLRowDecodable {
    /// The room.
    let room: RoomNid
    /// The encoded display name.
    let displayName: [UInt8]
    /// `avatar_mxc`.
    let avatar: String?
    /// `kind`.
    let kind: RoomKind
    /// `directness`.
    let directness: Directness
    /// `encryption`.
    let encryption: EncryptionDisplay
    /// `latest_kind` with its column.
    let latest: LatestItem
    /// `preview_text`, sealed or plain.
    let previewText: [UInt8]?
    /// `preview_state`.
    let previewState: PreviewState
    /// `bump_commit`, `bump_ts`.
    let activity: ActivityKey
    /// `send_queue`.
    let sendQueue: SendQueueState
    /// `tags`.
    let tags: [UInt8]
    /// `predecessor_nid`.
    let predecessor: RoomNid?
    /// `successor_nid`.
    let successor: RoomNid?
    /// `health`.
    let health: SummaryHealth

    /// Decodes the row; a latest kind whose column disagrees is `corruptRow(.missingColumn)`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        room = try RelationColumns.room(row, 0)
        displayName = try row.blob(1)
        avatar = try row.optionalText(3)
        kind = try row.code(RoomKind.self, 4)
        directness = try row.code(Directness.self, 5)
        encryption = try row.code(EncryptionDisplay.self, 6)
        let event = try RelationColumns.optionalEvent(row, 8)
        let transaction = try RelationColumns.optionalTransaction(row, 9)
        latest =
            switch (try row.code(LatestKind.self, 7), event, transaction) {
            case (.none, _, _): .none
            case (.event, .some(let event), _): .event(event)
            case (.event, .none, _): throw row.failure(8, .missingColumn)
            case (.outgoing, _, .some(let transaction)): .outgoing(transaction)
            case (.outgoing, _, .none): throw row.failure(9, .missingColumn)
            }
        previewText = try row.optionalBlob(10)
        previewState = try row.code(PreviewState.self, 11)
        activity = ActivityKey(commit: try row.int64(12), timestamp: try row.int64(13))
        sendQueue = try row.code(SendQueueState.self, 14)
        tags = try row.blob(15)
        predecessor = try SummaryColumns.optionalRoom(row, 16)
        successor = try SummaryColumns.optionalRoom(row, 17)
        health = try row.code(SummaryHealth.self, 18)
    }

    /// The value this row stores, with the preview opened; an encoding this build does not write is
    /// `corruptRow`.
    func value<Store: SummaryReading & ~Copyable>(in store: borrowing Store) throws(StoreFailure) -> SummaryRowValue {
        guard let name = ResolvedRoomName(encoded: displayName) else {
            throw .corruptRow(RowLocation(module: .sync, column: "room_summary.display_name", defect: .undecodableJSON))
        }
        guard let tags = RoomTags(encoded: tags) else {
            throw .corruptRow(RowLocation(module: .sync, column: "room_summary.tags", defect: .undecodableJSON))
        }
        let avatar = try self.avatar.map { text throws(StoreFailure) in
            guard let uri = try? MxcUri(text) else {
                throw .corruptRow(RowLocation(module: .sync, column: "room_summary.avatar_mxc", defect: .outOfRange))
            }
            return uri
        }
        return SummaryRowValue(
            room: room, name: name, avatar: avatar, kind: kind, directness: directness, encryption: encryption, latest: latest,
            preview: try preview(in: store), activity: activity, sendQueue: sendQueue, tags: tags,
            predecessor: predecessor.map(RoomReference.interned), successor: successor.map(RoomReference.interned), health: health)
    }

    /// The preview the row stores.
    private func preview<Store: SummaryReading & ~Copyable>(in store: borrowing Store) throws(StoreFailure) -> SummaryPreview {
        switch (previewState, previewText) {
        case (.text, .some(let bytes)):
            return .text(try PreviewSealing.text(bytes, room: room, sealing: PreviewProtection(encryption), in: store))
        case (.text, .none):
            throw .corruptRow(RowLocation(module: .sync, column: "room_summary.preview_text", defect: .missingColumn))
        case (.undecryptable, _): return .undecryptable
        case (.redacted, _): return .redacted
        case (.media, _): return .media
        case (.none, _): return .none
        }
    }
}

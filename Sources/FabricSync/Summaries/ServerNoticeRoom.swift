internal import FabricJSON
package import FabricProtocol
package import FabricStore

/// DC's reads of the server-notices rule (`ServerNoticeRoom`, FabricProtocol, the one definition), from the room's
/// `m.tag` account data (primary data, so a projection reads it in the transaction that wrote the tag): the unread
/// counts leave an ignored notice uncounted, PN's ledger records it as `suppressed(.serverNoticeOutsideNoticeRoom)`,
/// the timeline and the thread surfaces hide it, and the room-list preview never takes it as the room's latest event
/// (DC 10.3). The search index keeps the notice's text and its query hides it with the same rule (DC 14.2, CR-W6-15).
///
/// ```swift
/// if try ServerNoticeRoom.of(room, in: txn).ignores(type: event.type, content: content) { return .notCounted }
/// ```
extension ServerNoticeRoom {
    /// The status the room's tags give.
    package init(_ tags: RoomTags) {
        self.init(tagNames: tags.entries.map(\.name))
    }

    /// The status of `room` from its stored `m.tag`; an absent or unreadable document has no tags.
    package static func of<Store: RoomStateQuerying & ~Copyable>(_ room: RoomNid, in store: borrowing Store) throws(StoreFailure)
        -> ServerNoticeRoom
    {
        ServerNoticeRoom(try RoomTags.stored(of: room, in: store))
    }

    /// Whether the running transaction wrote `room`'s `m.tag`, so what the room ignores may have changed and
    /// anything computed from it (the room's counts, its latest-event pointer) has to be computed again.
    static func tagWritten(room: RoomNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        try !txn.query(TagWrittenQuery.inPendingCommit, room).isEmpty
    }
}

extension RoomTags {
    /// The tags of `room`'s stored `m.tag`; an absent or unreadable document has no tags.
    static func stored<Store: RoomStateQuerying & ~Copyable>(of room: RoomNid, in store: borrowing Store) throws(StoreFailure) -> RoomTags {
        guard let bytes = try store.query(RoomAccountDataQuery.content, Parameters(room, "m.tag")).first,
            let content = try? TagContent(json: JSONDocument.parse(bytes).root)
        else {
            return .untagged
        }
        return RoomTags(content)
    }
}

/// Whether a room's `m.tag` was written by the running transaction (hot: once per counted room whose account
/// data changed).
private enum TagWrittenQuery: StoreQuery {
    /// By room, against the pending commit.
    case inPendingCommit

    /// The room.
    typealias Bindings = RoomNid
    /// A row exists when the document was written in the pending commit.
    typealias Row = Int64

    /// The SQL; every writer of room account data stamps `updated_commit` with the pending commit.
    var sql: StaticString {
        """
        SELECT 1 FROM account_data
        WHERE scope = 2 AND room_nid = ? AND type = 'm.tag' AND updated_commit = (SELECT commit_seq + 1 FROM store_meta WHERE id = 1)
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per counted room with an account-data mark.
    var heat: StatementHeat { .hot }
}

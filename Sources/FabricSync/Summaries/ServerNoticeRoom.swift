package import FabricJSON
package import FabricProtocol
package import FabricStore

/// Whether a room is the homeserver's server-notices room, the one room where an `m.server_notice` message is
/// what it claims to be (DC 9.9; spec `server_notices.md`: the room carries the `m.server_notice` tag, and the
/// msgtype "outside of the server notice room must be ignored by clients").
///
/// It is DC's one answer to that question, read from the room's `m.tag` account data (primary data, so a
/// projection reads it in the transaction that wrote the tag) through the spec's rule (`ServerNoticeRule`, which
/// FabricSearch reads too): the unread counts leave an ignored notice uncounted, PN's ledger records it as
/// `suppressed(.serverNoticeOutsideNoticeRoom)`, the timeline and the thread surfaces hide it, the room-list preview
/// never takes it as the room's latest event (DC 10.3), and the pinned list and the active notices treat it as not
/// displayable (`PinClassifier`), so a notice any member of another room sends is never counted, notified, previewed,
/// pinned or styled as the homeserver's. The search index keeps its text and the query hides it (DC 14.2, CR-W6-15).
///
/// ```swift
/// if try ServerNoticeRoom.of(room, in: txn).ignores(type: event.type, content: content) { return .notCounted }
/// ```
package enum ServerNoticeRoom: Sendable, Equatable {
    /// The room carries the `m.server_notice` tag: its notices are ordinary messages.
    case tagged
    /// The room lacks the tag: an `m.server_notice` message in it is ignored.
    case untagged

    /// The `msgtype` of a server notice.
    package static let messageType = ServerNoticeRule.messageType

    /// The status the room's tags give.
    package init(_ tags: RoomTags) {
        self = ServerNoticeRule.marksNoticeRoom(tagNames: tags.entries.map(\.name)) ? .tagged : .untagged
    }

    /// The status of `room` from its stored `m.tag`; an absent or unreadable document has no tags.
    package static func of<Store: RoomStateQuerying & ~Copyable>(_ room: RoomNid, in store: borrowing Store) throws(StoreFailure)
        -> ServerNoticeRoom
    {
        ServerNoticeRoom(try RoomTags.stored(of: room, in: store))
    }

    /// Whether this room ignores an event of `type` with `content`: only an `m.room.message` whose `msgtype` is
    /// `m.server_notice` in an untagged room is ignored.
    package func ignores(type: String, content: JSONView?) -> Bool {
        guard self == .untagged, type == "m.room.message" else {
            return false
        }
        return (try? content?["msgtype"]?.string()) == Self.messageType
    }

    /// Whether this room ignores a message of `kind`: only a server notice in an untagged room is ignored.
    package func ignores(_ kind: MessageKind) -> Bool {
        guard case .serverNotice = kind else {
            return false
        }
        return self == .untagged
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

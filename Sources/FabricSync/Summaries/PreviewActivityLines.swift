internal import FabricCore
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore

/// The activity lines a room's preview leaves out (DESIGN 3.8.8.7, DC 10.3): the account's and the room's
/// `app.fabric.activity_lines` as the store holds them from sync, so the rebuild, the incremental pointer and the audit
/// read the same primary data (DC 4.1). This Mac's pending edits are not read: the preview follows a choice once the
/// server took it, as it follows `m.tag`, while the open message list follows it at once (`ActivityLineChoices`).
///
/// Two of the kinds can be a preview candidate (`LatestEvent`): joins and leaves (another person's invitation) and
/// unsupported lines (a candidate type whose content does not decode). A change of either kind finds the pointer again:
/// the room's document marks its room when sync stores it, and a global write that changes either marks every summarised
/// room (`scopes(replacingWith:in:)`); `RoomSummary` starts the pointer afresh where `written(room:in:)`.
///
/// ```swift
/// let activity = try PreviewActivityLines.of(room, in: store)   // what the room's preview leaves out
/// ```
enum PreviewActivityLines {
    /// The kinds a preview candidate can be.
    static let candidateKinds: Set<ActivityLineKind> = [.joinsAndLeaves, .unsupported]

    /// What `room` leaves out under the stored documents; a newer build's document hides nothing, as it reads as absent.
    static func of<Store: RoomStateQuerying & ~Copyable>(_ room: RoomNid, in store: borrowing Store) throws(StoreFailure)
        -> ActivityLineVisibility
    {
        let global = try store.query(PreviewActivityLinesQuery.global, ActivityLinesDocument.type).first
        let local = try store.query(RoomAccountDataQuery.content, Parameters(room, ActivityLinesDocument.type)).first
        return ActivityLineVisibility(settings: try settings(global), conversation: try conversation(local))
    }

    /// The marks of storing `content` as the account's document: the account, and every summarised room when the
    /// document changes whether a preview candidate's kind is hidden.
    static func scopes(replacingWith content: EventContentView, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Set<DirtyScope> {
        let before = try settings(try txn.query(PreviewActivityLinesQuery.global, ActivityLinesDocument.type).first)
        let after = try settings(content.raw.bytes)
        guard before.hidden.intersection(candidateKinds) != after.hidden.intersection(candidateKinds) else {
            return [.account]
        }
        let rooms = try txn.query(SummarisedRoomsQuery.all, NoBindings()).compactMap { try? RoomId($0) }
        return Set([DirtyScope.account] + rooms.map(DirtyScope.room))
    }

    /// Whether the running transaction stored the account's or `room`'s document.
    static func written(room: RoomNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        guard try txn.query(PreviewActivityLinesQuery.writtenGlobal, ActivityLinesDocument.type).isEmpty else {
            return true
        }
        return try !txn.query(RoomActivityLinesWrittenQuery.inPendingCommit, Parameters(room, ActivityLinesDocument.type)).isEmpty
    }

    /// Settings' choices in stored `bytes`.
    private static func settings(_ bytes: [UInt8]?) throws(StoreFailure) -> ActivityLineSettings {
        let read = ActivityLineChoices.values(of: try ActivityLineChoices.document(bytes), as: ActivityLineSetting.self)
        return ActivityLineSettings(hidden: Set(read.values.filter { $0.value == .hide }.keys), origin: read.origin)
    }

    /// A conversation's overrides in stored `bytes`.
    private static func conversation(_ bytes: [UInt8]?) throws(StoreFailure) -> ConversationActivityLines {
        let read = ActivityLineChoices.values(of: try ActivityLineChoices.document(bytes), as: ActivityLineOverride.self)
        return ConversationActivityLines(overrides: read.values, origin: read.origin)
    }
}

/// The account's stored activity line document (hot: once per event whose candidacy is decided, and once per summarised
/// room; primary-key lookups).
private enum PreviewActivityLinesQuery: StoreQuery {
    /// Its content.
    case global
    /// A row when the running transaction stored it.
    case writtenGlobal

    /// The type.
    typealias Bindings = String
    /// The content bytes; any value for `writtenGlobal`.
    typealias Row = [UInt8]

    /// The SQL; every writer of account data stamps `updated_commit` with the pending commit.
    var sql: StaticString {
        switch self {
        case .global:
            "SELECT content FROM account_data WHERE scope = 1 AND room_nid = -1 AND type = ?1"
        case .writtenGlobal:
            """
            SELECT content FROM account_data
            WHERE scope = 1 AND room_nid = -1 AND type = ?1 AND updated_commit = (SELECT commit_seq + 1 FROM store_meta WHERE id = 1)
            """
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per candidacy decision and per summarised room.
    var heat: StatementHeat { .hot }
}

/// Whether the running transaction stored a room's activity line document (hot: once per summarised room).
private enum RoomActivityLinesWrittenQuery: StoreQuery {
    /// Against the pending commit.
    case inPendingCommit

    /// The room and the type.
    typealias Bindings = Parameters<RoomNid, String>
    /// A row exists when the document was written in the pending commit.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        """
        SELECT 1 FROM account_data
        WHERE scope = 2 AND room_nid = ?1 AND type = ?2 AND updated_commit = (SELECT commit_seq + 1 FROM store_meta WHERE id = 1)
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per summarised room.
    var heat: StatementHeat { .hot }
}

/// Every room with a summary.
private enum SummarisedRoomsQuery: StoreQuery {
    /// All of them.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// A room ID.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT r.room_id FROM room_summary AS s JOIN room_ref AS r ON r.room_nid = s.room_nid" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

package import FabricCore
internal import FabricJSON
package import FabricStore

/// A saved view's stable identity, filter baseline and display choice. The title and filter definition share a
/// sealed field in the account's store. Ad hoc search, row selection and open detail belong to the window.
package struct ActivitySavedView: Sendable, Equatable {
    package let id: String
    package var title: UserText
    package var query: ActivityQuery
    package var dense: Bool
    package var hidden: Bool

    package init(id: String, title: UserText, query: ActivityQuery, dense: Bool = false, hidden: Bool = false) {
        self.id = id
        self.title = title
        self.query = query
        self.dense = dense
        self.hidden = hidden
    }

    private init(row: ActivitySavedViewRow, definition: JSONView) throws(JSONDecodingError) {
        id = row.id
        title = try definition.decode(UserText.self, at: "title")
        dense = row.dense
        hidden = row.hidden
        var query = ActivityQuery()
        query.types = ActivityReasons(rawValue: try definition["types"]?.int64() ?? 0)
        query.senders = ActivitySenderFilter(rawValue: try definition["senders"]?.int64() ?? 0) ?? .all
        query.vipOnly = try definition["vip"]?.bool() ?? false
        query.cleared = try definition["cleared"]?.bool() ?? false
        query.unreadOnly = try definition["unread"]?.bool() ?? false
        query.oldestFirst = try definition["oldest"]?.bool() ?? false
        if let scopes = definition["rooms"] {
            query.rooms = Set(try scopes.elements().map { room throws(JSONDecodingError) in try room.decode(RoomId.self) })
        }
        if let scopes = definition["scopes"] {
            query.scopes = Set(try scopes.elements().map { scope throws(JSONDecodingError) in ActivityScope(storedID: try scope.string()) })
        }
        self.query = query
    }

    private var definition: JSONValue {
        var object = [
            JSONObject.Member(key: "title", value: title.storedJSON()),
            JSONObject.Member(key: "types", value: .number(JSONNumber(query.types.rawValue))),
            JSONObject.Member(key: "unread", value: .bool(query.unreadOnly)),
            JSONObject.Member(key: "senders", value: .number(JSONNumber(query.senders.rawValue))),
            JSONObject.Member(key: "vip", value: .bool(query.vipOnly)),
            JSONObject.Member(key: "cleared", value: .bool(query.cleared)),
            JSONObject.Member(key: "oldest", value: .bool(query.oldestFirst)),
        ]
        if let rooms = query.rooms {
            object.append(JSONObject.Member(key: "rooms", value: .array(rooms.map(\.rawValue).sorted().map(JSONValue.string))))
        }
        if !query.scopes.isEmpty {
            object.append(JSONObject.Member(key: "scopes", value: .array(query.scopes.map(\.storedID).sorted().map(JSONValue.string))))
        }
        return .object(JSONObject(members: object))
    }

    /// Views in their saved order, including built-in tabs with a saved density or visibility choice.
    package static func read(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [Self] {
        var result: [Self] = []
        for row in try snapshot.query(ActivitySavedViewRead.all, NoBindings()) {
            let bytes = try snapshot.unseal(row.definition, column: column, rowKey: Array(row.id.utf8))
            do {
                result.append(try ActivitySavedView(row: row, definition: JSONDocument.parse(bytes).root))
            } catch {
                throw .corruptRow(RowLocation(module: .notify, column: "activity_view.definition", defect: .undecodableJSON))
            }
        }
        return result
    }

    /// Saves the view without disturbing its position. A new view follows the existing ones.
    package func save(in txn: inout WriteTransaction) throws(StoreFailure) {
        guard !id.isEmpty, title != UserText(""), id.utf8.count <= 128 else { return }
        let blob = try txn.seal(definition.encoded(), column: Self.column, rowKey: Array(id.utf8))
        try txn.execute(ActivitySavedViewWrite.save, Parameters(id, blob, dense ? 1 : 0, hidden ? 1 : 0),
                        effect: .changes([.activityInbox: [.account]]))
    }

    package static func delete(_ id: String, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard !["all", "direct", "mentions", "threads"].contains(id) else { return }
        try txn.execute(ActivitySavedViewDelete.one, id, effect: .changes([.activityInbox: [.account]]))
    }

    private static let column = SealedColumn(module: .notify, table: "activity_view", column: "definition")
}

private enum ActivitySavedViewRead: StoreQuery {
    case all
    typealias Bindings = NoBindings
    typealias Row = ActivitySavedViewRow
    var module: SchemaModuleID { .notify }
    var sql: StaticString {
        "SELECT view_id, definition, dense, hidden FROM activity_view WHERE deleted = 0 ORDER BY position, view_id"
    }
}

private struct ActivitySavedViewRow: Sendable, SQLRowDecodable {
    let id: String
    let definition: SealedBlob
    let dense: Bool
    let hidden: Bool

    init(row: borrowing RowCursor) throws(StoreFailure) {
        id = try row.text(0)
        definition = try row.sealed(1)
        dense = try row.int64(2) != 0
        hidden = try row.int64(3) != 0
    }
}

private enum ActivitySavedViewWrite: StoreStatement {
    case save
    typealias Bindings = Parameters<String, SealedBlob, Int, Int>
    var module: SchemaModuleID { .notify }
    var sql: StaticString {
        """
        INSERT INTO activity_view (view_id, position, definition, dense, hidden, deleted)
        VALUES (?1, (SELECT coalesce(max(position), 0) + 1 FROM activity_view), ?2, ?3, ?4, 0)
        ON CONFLICT (view_id) DO UPDATE SET definition = excluded.definition, dense = excluded.dense, hidden = excluded.hidden
        WHERE deleted = 0
        """
    }
}

private enum ActivitySavedViewDelete: StoreStatement {
    case one
    typealias Bindings = String
    var module: SchemaModuleID { .notify }
    var sql: StaticString { "UPDATE activity_view SET deleted = 1 WHERE view_id = ?1" }
}

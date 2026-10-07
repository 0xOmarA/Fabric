import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestHarness
import FabricWork
import Foundation

/// What the room-administration integration tests read of Alice's store.
extension AdminOwner {
    /// The rooms of the room list, in list order.
    func listedRooms() async throws -> [RoomId] {
        try await read { snapshot throws(StoreFailure) in
            var rooms: [RoomId] = []
            for row in try snapshot.query(ListedRoomsProbe.all, NoBindings()) {
                if case .interned(let room) = try snapshot.identifier(of: row.room) {
                    rooms.append(room)
                }
            }
            return rooms
        }
    }

    /// The text of a global account-data document, `nil` when the store holds none.
    func globalDocument(_ type: String) async throws -> String? {
        try await read { snapshot throws(StoreFailure) in
            try snapshot.query(GlobalDocumentProbe.ofType, type).first.map { String(decoding: $0, as: UTF8.self) }
        }
    }

    /// The text of a room's account-data document, `nil` when the store holds none.
    func roomDocument(_ type: String, of room: RoomId) async throws -> String? {
        try await read { snapshot throws(StoreFailure) in
            guard case .interned(let nid) = try snapshot.lookup(room) else {
                return nil
            }
            return try snapshot.query(RoomDocumentProbe.ofRoom, Parameters(nid.value, type)).first.map { String(decoding: $0, as: UTF8.self) }
        }
    }

    /// The number of live intents whose kind starts with `prefix`.
    func liveIntents(_ prefix: String) async throws -> Int {
        try await read { snapshot throws(StoreFailure) in try snapshot.query(LiveIntentsOfKind.live, prefix + "%").count }
    }
}

/// What the tests set and read on the server directly, as another client would.
extension EngineFixture {
    /// Tags `room` for Alice with `tag` at `order`.
    func tag(_ room: RoomId, _ tag: String, order: String) async throws {
        _ = try await net.instance.request(
            RawAdminRequest(
                method: .put, path: "/_matrix/client/v3/user/\(alice.rawValue)/rooms/\(room.rawValue)/tags/\(tag)",
                body: ["order": .number(try JSONNumber(order))]), as: net.alice
        ).requiring(status: 200..<300, path: "tags")
    }

    /// Creates Alice's push rule `rule` of `kind` with `body`.
    func putPushRule(_ kind: String, _ rule: String, _ body: JSONValue) async throws {
        _ = try await net.instance.request(
            RawAdminRequest(method: .put, path: "/_matrix/client/v3/pushrules/global/\(kind)/\(rule)", body: body), as: net.alice
        ).requiring(status: 200..<300, path: "pushrules")
    }

    /// The tags the server holds for Alice in `room`.
    func tags(of room: RoomId) async throws -> JSONValue {
        let response = try await net.instance.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/user/\(alice.rawValue)/rooms/\(room.rawValue)/tags"), as: net.alice
        ).requiring(status: 200..<300, path: "tags")
        return try response.document().root.member("tags").value()
    }

    /// Alice's global push rules of `kind` as the server holds them.
    func pushRules(_ kind: String) async throws -> [JSONValue] {
        let response = try await net.instance.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/pushrules/"), as: net.alice
        ).requiring(status: 200..<300, path: "pushrules")
        return try response.document().root.member("global").member(JSONKey(kind)).elements().map { try $0.value() }
    }

    /// The content of the state event of `room` with `type`, as the server holds it.
    func stateContent(_ type: String, of room: RoomId) async throws -> JSONValue {
        let response = try await net.instance.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(room.rawValue)/state/\(type)/"), as: net.alice
        ).requiring(status: 200..<300, path: "state")
        return try response.document().root.value()
    }
}

/// Every room of the room list.
enum ListedRoomsProbe: StoreQuery {
    /// In list order.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// A listed room.
    typealias Row = ListedRoomRow

    /// The SQL.
    var sql: StaticString { "SELECT room_nid FROM room_list_entry ORDER BY sort_key" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One listed room's integer.
struct ListedRoomRow: Sendable, SQLRowDecodable {
    /// The room.
    let room: RoomNid

    /// Decodes column 0.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        room = try RoomNid(row: row)
    }
}

/// A global account-data document's content bytes.
enum GlobalDocumentProbe: StoreQuery {
    /// By type.
    case ofType

    /// The type.
    typealias Bindings = String
    /// The bytes.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT content FROM account_data WHERE scope = 1 AND room_nid = -1 AND type = ?1" }
    /// `sync`.
    var module: SchemaModuleID { SyncModule.id }
}

/// A room account-data document's content bytes.
enum RoomDocumentProbe: StoreQuery {
    /// By room and type.
    case ofRoom

    /// The room and the type.
    typealias Bindings = Parameters<Int64, String>
    /// The bytes.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT content FROM account_data WHERE scope = 2 AND room_nid = ?1 AND type = ?2" }
    /// `sync`.
    var module: SchemaModuleID { SyncModule.id }
}

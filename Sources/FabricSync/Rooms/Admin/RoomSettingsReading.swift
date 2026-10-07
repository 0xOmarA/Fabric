internal import FabricCore
internal import FabricJSON
package import FabricStore

/// Reads of the documents the room and account settings surfaces show (DC 9.9, 13), from a snapshot of the
/// account store: one global account-data document and one state key, parsed once.
///
/// A document whose stored bytes no longer parse is store damage (`corruptRow`), never an absent document;
/// content the server sent that does not decode into its model reads as the model's lenient form.
enum RoomSettingsReading {
    /// The content of the global account-data document of `type`, `nil` when the account holds none.
    static func globalContent<Store: RoomStateQuerying & ~Copyable>(_ type: String, in store: borrowing Store) throws(StoreFailure) -> JSONDocument? {
        guard let bytes = try store.query(AccountDocumentQuery.global, type).first else {
            return nil
        }
        do {
            return try JSONDocument.parse(bytes)
        } catch {
            throw .corruptRow(RowLocation(module: .sync, column: "account_data.content", defect: .undecodableJSON))
        }
    }

    /// The valid content of the state key of `room` with `type` and `stateKey`, `nil` when the key reads as absent.
    static func stateContent<Store: RoomStateQuerying & ~Copyable>(room: RoomNid, type: String, stateKey: String, in store: borrowing Store)
        throws(StoreFailure) -> JSONView?
    {
        try store.query(StateContentQuery.byKey, Parameters(room, type, stateKey)).first?.validContent()
    }

    /// Whether a state key of `type` without a valid row is confirmed absent from `room` or only unknown, by the room's
    /// state coverage (DC 6.7): a room loaded with only the skeleton's types knows nothing of a guest-access event or an
    /// image pack, so their absence there is "not loaded", never "not set".
    static func absence<Store: RoomStateQuerying & ~Copyable>(of type: String, in room: RoomNid, in store: borrowing Store)
        throws(StoreFailure) -> StateKeyAbsence
    {
        guard let eventType = try? EventType(type), case .known(let meta) = try RoomMetaStore.presence(of: room, in: store) else {
            return .unknown(.notYetLoaded)
        }
        return meta.stateCoverage.absence(of: eventType)
    }

    /// Every state key of `room` that holds an event of `type`, in key order.
    static func stateKeys<Store: RoomStateQuerying & ~Copyable>(room: RoomNid, type: String, in store: borrowing Store) throws(StoreFailure) -> [String] {
        try store.query(StateKeysOfTypeQuery.keys, Parameters(room, type)).map(\.key)
    }
}

/// One global account-data document.
enum AccountDocumentQuery: StoreQuery {
    /// By type.
    case global

    /// The type.
    typealias Bindings = String
    /// The content bytes.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT content FROM account_data WHERE scope = 1 AND room_nid = -1 AND type = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The state keys of one type in one room.
enum StateKeysOfTypeQuery: StoreQuery {
    /// By room and type.
    case keys

    /// The room and the type.
    typealias Bindings = Parameters<RoomNid, String>
    /// One state key.
    typealias Row = StateKeyRow

    /// The SQL: a prefix seek of the primary key `(room_nid, type, state_key)`.
    var sql: StaticString { "SELECT state_key FROM room_state WHERE room_nid = ?1 AND type = ?2 ORDER BY state_key" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One `room_state.state_key`.
struct StateKeyRow: Sendable, Equatable, SQLRowDecodable {
    /// The state key.
    let key: String

    /// Decodes column 0.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        key = try row.text(0)
    }
}

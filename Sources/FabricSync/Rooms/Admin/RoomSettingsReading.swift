internal import FabricCore
internal import FabricJSON
internal import FabricStore

/// Reads of the documents the room and account settings surfaces show (DC 9.9, 13), from a snapshot of the
/// account store: one global account-data document and one state key, parsed once.
///
/// A document whose stored bytes no longer parse is store damage (`corruptRow`), never an absent document;
/// content the server sent that does not decode into its model reads as the model's lenient form.
enum RoomSettingsReading {
    /// The content of the global account-data document of `type`, `nil` when the account holds none.
    static func globalContent<Store: ReadableTransaction & ~Copyable>(_ type: String, in store: borrowing Store) throws(StoreFailure) -> JSONDocument? {
        guard let bytes = try store.query(accountDocumentQuery, type).first else {
            return nil
        }
        do {
            return try JSONDocument.parse(bytes)
        } catch {
            throw .corruptRow(RowLocation(module: .sync, column: "account_data.content", defect: .undecodableJSON))
        }
    }

    /// The valid content of the state key of `room` with `type` and `stateKey`, `nil` when the key reads as absent.
    static func stateContent<Store: ReadableTransaction & ~Copyable>(room: RoomNid, type: String, stateKey: String, in store: borrowing Store)
        throws(StoreFailure) -> JSONView?
    {
        try store.query(RoomStateSQL.contentByKey, Parameters(room, type, stateKey)).first?.validContent()
    }

    /// Whether a state key of `type` without a valid row is confirmed absent from `room` or only unknown, by the room's
    /// state coverage (DC 6.7): a room loaded with only the skeleton's types knows nothing of a guest-access event or an
    /// image pack, so their absence there is "not loaded", never "not set".
    static func absence<Store: ReadableTransaction & ~Copyable>(of type: String, in room: RoomNid, in store: borrowing Store)
        throws(StoreFailure) -> StateKeyAbsence
    {
        guard let eventType = try? EventType(type), case .known(let meta) = try RoomMetaStore.presence(of: room, in: store) else {
            return .unknown(.notYetLoaded)
        }
        return meta.stateCoverage.absence(of: eventType)
    }

    /// Every state key of `room` that holds an event of `type`, in key order.
    static func stateKeys<Store: ReadableTransaction & ~Copyable>(room: RoomNid, type: String, in store: borrowing Store) throws(StoreFailure) -> [String] {
        try store.query(stateKeysOfTypeQuery, Parameters(room, type))
    }
}

/// One global account-data document.
/// Binds the type.
let accountDocumentQuery: some StoreQuery<String, [UInt8]> = SyncModule.query(
    "SELECT content FROM account_data WHERE scope = 1 AND room_nid = -1 AND type = ?1"
)

/// The state keys of one type in one room.
/// Binds the room and the type.
/// A prefix seek of the primary key `(room_nid, type, state_key)`.
private let stateKeysOfTypeQuery: some StoreQuery<Parameters<RoomNid, String>, String> = SyncModule.query(
    "SELECT state_key FROM room_state WHERE room_nid = ?1 AND type = ?2 ORDER BY state_key"
)

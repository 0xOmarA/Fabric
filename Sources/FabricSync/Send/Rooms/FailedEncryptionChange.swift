package import FabricCore
package import FabricJSON
package import FabricStore
package import FabricWork

/// A change of a room's encryption this account queued that failed at the server (DC 9.4; the lead's decision of
/// 2026-11-16): turning encryption on holds the room as expected encrypted from the press (`SetStateHandler`), and when
/// the change fails for good the room stays held, so nothing goes in clear without the person choosing it. Room Settings
/// and the conversation say "Couldn't turn on encryption." with Try Again (`RetryEncryptionChangeCommand`) and Keep
/// Unencrypted (`KeepUnencryptedCommand`).
///
/// ```swift
/// if let failed = try FailedEncryptionChange.failure(in: room, in: snapshot) { ... }   // the failed change's intent
/// ```
package enum FailedEncryptionChange {
    /// The failed change of `room`'s encryption that still holds it: the newest failed `sync.setState` of the room's
    /// `m.room.encryption`, while the room is expected encrypted by that change and not seen encrypted. The change runs on
    /// no lane (`SetStateKind.lane(for:)`); one queued by a build before 2026-11-17 is on the room's lane.
    package static func failure(in room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> IntentID? {
        guard case .interned(let nid) = try snapshot.lookup(room), try ExpectedEncryption.isTurnedOnHere(nid, in: snapshot) else {
            return nil
        }
        if case .encrypted = try RoomEncryptionStore.encryption(of: nid, in: snapshot) {
            return nil
        }
        for bytes in try snapshot.query(FailedStateChangeQuery.onLane, LaneKey.room(room).encoded) {
            guard let id = try? IntentID(bytes: bytes), case .found(let payload) = try IntentRecords.payload(of: id, as: SetStateKind.self, in: snapshot),
                payload.command.room == room, SetStateKind.changesEncryption(payload.command)
            else {
                continue
            }
            return id
        }
        return nil
    }

    /// `failure(in:in:)` inside the writer's transaction.
    static func failure(in room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> IntentID? {
        guard case .interned(let nid) = try txn.lookup(room), try ExpectedEncryption.isTurnedOnHere(nid, in: txn) else {
            return nil
        }
        if case .encrypted = try RoomEncryptionStore.encryption(of: nid, in: txn) {
            return nil
        }
        for bytes in try txn.query(FailedStateChangeQuery.onLane, LaneKey.room(room).encoded) {
            guard let id = try? IntentID(bytes: bytes), case .found(let payload) = try IntentRecords.payload(of: id, as: SetStateKind.self, in: txn),
                payload.command.room == room, SetStateKind.changesEncryption(payload.command)
            else {
                continue
            }
            return id
        }
        return nil
    }
}

/// Try Again on a failed change of a room's encryption: the change is sent again and the room stays held.
///
/// JSON form `{"room"}`.
package struct RetryEncryptionChangeCommand: CommandPayload {
    /// `sync.retryEncryptionChange`.
    package static let kind = CommandKindID("sync.retryEncryptionChange")
    /// One encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The room.
    package let room: RoomId

    /// The command for `room`.
    package init(room: RoomId) {
        self.room = room
    }

    /// Decodes `{"room"}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
    }

    /// Encodes `{"room"}`.
    package func jsonValue() -> JSONValue {
        ["room": room.jsonValue()]
    }
}

/// Keep Unencrypted on a failed change of a room's encryption (DC 9.4): the failed change is withdrawn, the hold it put
/// on the room is released for what is sent afterwards, and whatever it held meanwhile stays not sent
/// (`SendFailure.keptUnencrypted`), to go only if the person sends it again, told first that the conversation is not
/// encrypted.
///
/// JSON form `{"room"}`.
package struct KeepUnencryptedCommand: CommandPayload {
    /// `sync.keepUnencrypted`.
    package static let kind = CommandKindID("sync.keepUnencrypted")
    /// One encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The room.
    package let room: RoomId

    /// The command for `room`.
    package init(room: RoomId) {
        self.room = room
    }

    /// Decodes `{"room"}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
    }

    /// Encodes `{"room"}`.
    package func jsonValue() -> JSONValue {
        ["room": room.jsonValue()]
    }
}

/// Imports `RetryEncryptionChangeCommand`: reopens the failed change; a room whose change is not failed is left as it is.
struct RetryEncryptionChangeHandler: CommandHandler {
    /// The payload.
    typealias Payload = RetryEncryptionChangeCommand
    /// Intent control over the runtime's kinds.
    let control: IntentControl

    /// Reopens the change.
    func handle(_ command: ImportedCommand<RetryEncryptionChangeCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard let failed = try FailedEncryptionChange.failure(in: command.payload.room, in: txn) else {
            return
        }
        _ = try control.reopen(failed, in: &txn)
    }
}

/// Imports `KeepUnencryptedCommand`: the failed change goes, and the room is kept unencrypted
/// (`FailedEncryptionChange.keepUnencrypted`). A room whose change is not failed is left as it is.
struct KeepUnencryptedHandler: CommandHandler {
    /// The payload.
    typealias Payload = KeepUnencryptedCommand
    /// Intent control over the runtime's kinds.
    let control: IntentControl

    /// Releases the room.
    func handle(_ command: ImportedCommand<KeepUnencryptedCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        let room = command.payload.room
        guard let failed = try FailedEncryptionChange.failure(in: room, in: txn), case .interned(let nid) = try txn.lookup(room) else {
            return
        }
        _ = try control.cancel(failed, in: &txn)
        try FailedEncryptionChange.keepUnencrypted(room, nid: nid, control: control, in: &txn)
    }
}

extension FailedEncryptionChange {
    /// Keeps `room` unencrypted once its change of encryption will not be made (Keep Unencrypted, or Drop on the change
    /// held for want of a connection; DC 9.4, the lead's decisions of 2026-11-16 and 2026-11-17), in the caller's
    /// transaction: the hold the press put on the room is released (the `turnedOnHere` row goes; a room expected
    /// encrypted for another reason keeps its row), and every send of the room still on its way that nothing of has left
    /// this Mac ends not sent as `keptUnencrypted`, as does one that already ended not sent because the hold outlasted
    /// its wait (`serverNotAnswering`) or because the last check refused it in clear (`couldNotEncrypt`). A message typed
    /// in the belief that it would be encrypted then goes only through its own Send…, which says it will leave
    /// unencrypted (`RetryOutgoingCommand.unencrypted`); what is written afterwards goes as in any unencrypted room.
    static func keepUnencrypted(_ room: RoomId, nid: RoomNid, control: IntentControl, in txn: inout WriteTransaction) throws(StoreFailure) {
        try ExpectedEncryption.releaseTurnedOnHere(room, nid: nid, in: &txn)
        var held: [OutgoingRecord] = []
        for row in try txn.query(OutgoingRoomQuery.ofRoom, nid) {
            held.append(try row.record(in: txn))
        }
        for record in held {
            switch record.phase {
            case .sent, .withdrawn, .blocked:
                continue
            case .failed(.serverNotAnswering), .failed(.couldNotEncrypt):
                // It ended not sent while the room was held; it goes only when its person says unencrypted.
                try OutgoingRows.setPhase(.failed(.keptUnencrypted), of: record, in: &txn)
            case .failed:
                continue
            case .queued, .waiting, .uploading, .sending:
                if try control.end(record.intent, because: .preconditionFailed, in: &txn) {
                    try OutgoingRows.setPhase(.failed(.keptUnencrypted), of: record, in: &txn)
                }
            }
        }
    }

    /// Drop on a change turning a room's encryption on that was held for want of a connection (the lead's decision of
    /// 2026-11-17): the change goes and the room is kept unencrypted exactly as Keep Unencrypted keeps it
    /// (`keepUnencrypted`). False, and nothing done, when `intent` is not such a change; the caller drops it as any held
    /// act.
    package static func dropHeldChange(_ intent: IntentID, control: IntentControl, in txn: inout WriteTransaction) throws(StoreFailure) -> Bool {
        guard case .found(let header) = try IntentRecords.header(of: intent, in: txn), header.kind == SetStateKind.id,
            case .found(let payload) = try IntentRecords.payload(of: intent, as: SetStateKind.self, in: txn),
            SetStateKind.changesEncryption(payload.command)
        else {
            return false
        }
        guard case .cancelled = try control.dismiss(intent, in: &txn) else {
            return true
        }
        let room = payload.command.room
        guard case .interned(let nid) = try txn.lookup(room), try ExpectedEncryption.isTurnedOnHere(nid, in: txn) else {
            return true
        }
        try keepUnencrypted(room, nid: nid, control: control, in: &txn)
        return true
    }
}

/// The failed state changes on no lane or on one room's lane, newest first; the caller keeps those of its room.
nonisolated enum FailedStateChangeQuery: StoreQuery {
    /// On no lane or on the room's lane.
    case onLane

    /// The room lane's encoded key.
    typealias Bindings = String
    /// The intent's ID.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString {
        "SELECT intent_id FROM intent WHERE state = 5 AND (lane IS NULL OR lane = ?1) AND kind = 'sync.setState' ORDER BY created_commit DESC"
    }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}

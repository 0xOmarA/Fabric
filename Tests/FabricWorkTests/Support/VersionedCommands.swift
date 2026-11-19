import FabricCore
import FabricJSON
import FabricStore
import FabricWork

/// A command kind whose version 2 adds `gated`: a command without the gate is written at version 1, which expresses it,
/// so a build that reads only version 1 still imports it.
struct VersionedCommand: CommandPayload {
    /// `test.versionedCommand`.
    static let kind = CommandKindID("test.versionedCommand")
    /// Versions 1 and 2.
    static let payloadVersions = DeclaredPayloadVersions(oldestReadable: 1, current: 2)

    /// The room.
    let room: RoomId
    /// The text.
    let body: String
    /// Whether the command is gated, added in version 2.
    let gated: Bool

    /// Version 2 when gated, 1 otherwise.
    var writtenPayloadVersion: Int64? {
        gated ? 2 : 1
    }

    /// A command from its parts.
    init(room: RoomId, body: String, gated: Bool) {
        self.room = room
        self.body = body
        self.gated = gated
    }

    /// Decodes `{room, body, gated}`.
    init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
        body = try json.decode(String.self, at: "body")
        gated = try json.decode(Bool.self, at: "gated")
    }

    /// Encodes `{room, body}`, with `gated` only when it is set.
    func jsonValue() -> JSONValue {
        gated ? ["room": room.jsonValue(), "body": .string(body), "gated": .bool(true)] : ["room": room.jsonValue(), "body": .string(body)]
    }
}

/// The same command kind as a build that reads version 1 only: `{room, body}`.
struct VersionOneCommand: CommandPayload {
    /// `test.versionedCommand`.
    static let kind = VersionedCommand.kind
    /// Version 1 only.
    static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The room.
    let room: RoomId
    /// The text.
    let body: String

    /// Decodes `{room, body}`.
    init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
        body = try json.decode(String.self, at: "body")
    }

    /// Encodes `{room, body}`.
    func jsonValue() -> JSONValue {
        ["room": room.jsonValue(), "body": .string(body)]
    }
}

/// A command of the same kind written at version 1 without the text version 1 needs: the mistake the per-payload
/// versions must never make, so tests can show what an importer does with it.
struct MiswrittenCommand: CommandPayload {
    /// `test.versionedCommand`.
    static let kind = VersionedCommand.kind
    /// Versions 1 and 2, as the newer build declares them.
    static let payloadVersions = VersionedCommand.payloadVersions

    /// The room.
    let room: RoomId

    /// Version 1, which cannot express it.
    var writtenPayloadVersion: Int64? {
        1
    }

    /// A command in `room`.
    init(room: RoomId) {
        self.room = room
    }

    /// Decodes `{room}`.
    init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
    }

    /// Encodes `{room}`.
    func jsonValue() -> JSONValue {
        ["room": room.jsonValue()]
    }
}

/// The newer build's import of `VersionedCommand`: one send of its text.
struct VersionedCommandHandler: CommandHandler {
    /// Creates the intents.
    let creator: IntentCreator

    /// Version 1 has no gate; version 2 carries it.
    static func decodePayload(_ json: JSONView, version: PayloadVersion) throws(JSONDecodingError) -> VersionedCommand {
        switch version.value {
        case 1: VersionedCommand(room: try json.decode(RoomId.self, at: "room"), body: try json.decode(String.self, at: "body"), gated: false)
        default: try VersionedCommand(json: json)
        }
    }

    /// One send.
    func handle(_ command: ImportedCommand<VersionedCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        let payload = SendPayload(room: command.payload.room, body: command.payload.body, txnId: .generate())
        _ = try creator.insert(NewIntent<SendKind>(command: command.context, payload: payload), in: &txn)
    }
}

/// The older build's import of the same kind at version 1: one send of its text.
struct VersionOneCommandHandler: CommandHandler {
    /// Creates the intents.
    let creator: IntentCreator

    /// One send.
    func handle(_ command: ImportedCommand<VersionOneCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        let payload = SendPayload(room: command.payload.room, body: command.payload.body, txnId: .generate())
        _ = try creator.insert(NewIntent<SendKind>(command: command.context, payload: payload), in: &txn)
    }
}

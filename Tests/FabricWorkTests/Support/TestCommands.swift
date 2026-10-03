import FabricCore
import FabricJSON
import FabricStore
import FabricWork

/// The send command: imported into one `SendKind` intent that takes the command's ID and origin.
struct SendCommand: CommandPayload {
    /// `test.send`.
    static let kind = CommandKindID("test.send")
    /// One version.
    static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The room.
    let room: RoomId
    /// The text.
    let body: String
    /// The transaction ID, generated once at submission.
    let txnId: TransactionId

    /// A send.
    init(room: RoomId, body: String, txnId: TransactionId) {
        self.room = room
        self.body = body
        self.txnId = txnId
    }

    /// Decodes `{room, body, txnId}`.
    init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
        body = try json.decode(String.self, at: "body")
        txnId = try json.decode(TransactionId.self, at: "txnId")
    }

    /// Encodes `{room, body, txnId}`.
    func jsonValue() -> JSONValue {
        ["room": room.jsonValue(), "body": .string(body), "txnId": txnId.jsonValue()]
    }
}

/// Imports a send command.
struct SendHandler: CommandHandler {
    /// Creates the intents.
    let creator: IntentCreator

    /// One send intent per command.
    func handle(_ command: ImportedCommand<SendCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        let payload = SendPayload(room: command.payload.room, body: command.payload.body, txnId: command.payload.txnId)
        _ = try creator.insert(NewIntent<SendKind>(command: command.context, payload: payload), in: &txn)
    }
}

/// The create-room command.
struct CreateRoomCommand: CommandPayload {
    /// `test.createRoom`.
    static let kind = CommandKindID("test.createRoom")
    /// One version.
    static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The room's idempotency key.
    let key: String

    /// A creation.
    init(key: String) {
        self.key = key
    }

    /// Decodes `{key}`.
    init(json: JSONView) throws(JSONDecodingError) {
        key = try json.decode(String.self, at: "key")
    }

    /// Encodes `{key}`.
    func jsonValue() -> JSONValue {
        ["key": .string(key)]
    }
}

/// Imports a create-room command.
struct CreateRoomHandler: CommandHandler {
    /// Creates the intents.
    let creator: IntentCreator

    /// One creation intent per command.
    func handle(_ command: ImportedCommand<CreateRoomCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        _ = try creator.insert(
            NewIntent<CreateRoomKind>(command: command.context, payload: KeyPayload(key: command.payload.key)), in: &txn)
    }
}

/// The kinds and handlers the tests register.
enum TestRegistry {
    /// Every test kind of this build over one server.
    static func kinds(server: FakeServer) throws -> IntentKindRegistry {
        var kinds = IntentKindRegistry()
        try kinds.register(SendKind(server: server))
        try kinds.register(CreateRoomKind(server: server))
        try kinds.register(PolicyKind())
        try kinds.register(DocumentKind(server: server))
        try kinds.register(CheckedWriteKind(server: server))
        try kinds.register(JoinKind(server: server))
        try kinds.register(VersionedKind(server: server))
        return kinds
    }

    /// The handlers of the send and create-room commands.
    static func handlers(kinds: IntentKindRegistry) throws -> CommandHandlerRegistry {
        var handlers = CommandHandlerRegistry()
        try handlers.register(SendHandler(creator: IntentCreator(kinds: kinds)))
        try handlers.register(CreateRoomHandler(creator: IntentCreator(kinds: kinds)))
        return handlers
    }
}

/// Signals that go nowhere: the tests import directly.
struct SilentSignals: ProcessSignals {
    /// Drops the signal.
    func post(_ signal: ProcessSignal) {}

    /// No signals arrive.
    func incoming() -> AsyncStream<ProcessSignal> {
        AsyncStream { $0.finish() }
    }
}

/// Test identifiers.
enum TestRooms {
    /// Room R.
    static func r() throws -> RoomId { try RoomId("!r:example.org") }
    /// Room S.
    static func s() throws -> RoomId { try RoomId("!s:example.org") }
}

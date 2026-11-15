import FabricCore
import FabricWork

/// A homeserver stand-in for the engine's unit tests (weaker oracle: the engine is checked against this
/// model's request log, not against tuwunel; the integration variants of these tests run in later packages).
///
/// It records every request, keeps sent events by transaction ID (a resend with the same ID is deduplicated,
/// as the spec requires of servers, F18), holds one shared document and one checked value, and answers each
/// operation from a script that defaults to "deliver".
actor FakeServer {
    /// Every request in arrival order.
    private(set) var requests: [ServerRequest] = []
    /// Delivered events by transaction ID.
    private(set) var events: [String: String] = [:]
    /// Delivered event bodies in delivery order, once each.
    private(set) var timeline: [String] = []
    /// Rooms created, by idempotency key, in creation order.
    private(set) var rooms: [String] = []
    /// The shared document's current text.
    private(set) var document = "base"
    /// The checked value.
    private(set) var checkedValue = "A"
    /// Rooms the user joined.
    private(set) var joined: Set<String> = []
    /// Scripted replies per operation, consumed in order.
    private var scripts: [ServerOperation: [ServerReply]] = [:]
    /// What a refused connection also does to the client's conditions (its path drops), so the engine waits for the
    /// path instead of trying again at once.
    private var onRefusal: (@Sendable () -> Void)?

    /// Runs `action` whenever a scripted `refuseConnection` is answered.
    func whenRefused(_ action: @escaping @Sendable () -> Void) {
        onRefusal = action
    }

    /// Queues replies for the next requests of `operation`.
    func script(_ operation: ServerOperation, _ replies: [ServerReply]) {
        scripts[operation, default: []].append(contentsOf: replies)
    }

    /// Sets the document as another device would.
    func editDocument(_ text: String) {
        document = text
    }

    /// Sets the checked value as another device would.
    func setCheckedValue(_ value: String) {
        checkedValue = value
    }

    /// The requests of one operation.
    func requests(of operation: ServerOperation) -> [ServerRequest] {
        requests.filter { $0.operation == operation }
    }

    /// `PUT /send/{txnId}`: delivers once per transaction ID; returns the event ID.
    func send(txnId: String, body: String) throws(RemoteFailure) -> String {
        try perform(.send, key: txnId, body: body) {
            if events[txnId] == nil {
                events[txnId] = body
                timeline.append(body)
            }
            return "$event-\(txnId)"
        }
    }

    /// `POST /createRoom` with an idempotency key; returns the room ID.
    func createRoom(key: String) throws(RemoteFailure) -> String {
        try perform(.createRoom, key: key, body: "") {
            rooms.append(key)
            return "!room-\(key):example.org"
        }
    }

    /// Whether a room with the key exists (the read-back of `createRoom`); recorded as a `findRoom` request.
    func hasRoom(key: String) -> Bool {
        requests.append(ServerRequest(operation: .findRoom, key: key, body: ""))
        return rooms.contains(key)
    }

    /// Whether the user is joined to the room (the read-back of `join`); recorded as a `readMembership`
    /// request.
    func isJoined(room: String) -> Bool {
        requests.append(ServerRequest(operation: .readMembership, key: room, body: ""))
        return joined.contains(room)
    }

    /// `GET` the shared document.
    func fetchDocument() throws(RemoteFailure) -> String {
        try perform(.fetchDocument, key: "document", body: "") { document }
    }

    /// `PUT` the shared document's whole value.
    func putDocument(_ text: String) throws(RemoteFailure) -> String {
        try perform(.putDocument, key: "document", body: text) {
            document = text
            return text
        }
    }

    /// Reads the checked value.
    func check() throws(RemoteFailure) -> String {
        try perform(.check, key: "value", body: "") { checkedValue }
    }

    /// Writes the checked value.
    func write(_ value: String) throws(RemoteFailure) -> String {
        try perform(.write, key: "value", body: value) {
            checkedValue = value
            return value
        }
    }

    /// `POST /join`.
    func join(room: String) throws(RemoteFailure) -> String {
        try perform(.join, key: room, body: "") {
            joined.insert(room)
            return room
        }
    }

    /// Records the request and applies the next scripted reply around `effect`.
    private func perform(_ operation: ServerOperation, key: String, body: String, effect: () -> String)
        throws(RemoteFailure) -> String
    {
        requests.append(ServerRequest(operation: operation, key: key, body: body))
        let reply = scripts[operation]?.isEmpty == false ? scripts[operation, default: []].removeFirst() : .deliver
        switch reply {
        case .deliver:
            return effect()
        case .deliverAndDropResponse:
            _ = effect()
            throw .classified(.outcomeUnknown)
        case .acknowledgeWithoutEffect:
            return key
        case .failBeforeDelivery(let failure):
            throw .classified(failure)
        case .refuseConnection:
            onRefusal?()
            throw .notSent(.connectivity)
        case .needUser(let reason):
            throw .needsUser(reason)
        case .reject(let code):
            guard let errorCode = try? ErrorCode(code) else {
                throw .classified(.localFault)
            }
            throw .rejected(errorCode)
        }
    }
}

/// One request the fake server received.
struct ServerRequest: Sendable, Equatable {
    /// The operation.
    let operation: ServerOperation
    /// Its key (transaction ID, room, document).
    let key: String
    /// Its body.
    let body: String
}

/// The operations of the fake server.
enum ServerOperation: Sendable, Hashable {
    /// Send a room event.
    case send
    /// Create a room.
    case createRoom
    /// Read the shared document.
    case fetchDocument
    /// Write the shared document.
    case putDocument
    /// Read the checked value.
    case check
    /// Write the checked value.
    case write
    /// Join a room.
    case join
    /// Read back whether a room with an idempotency key exists.
    case findRoom
    /// Read back whether the user is joined to a room.
    case readMembership
}

/// How the fake server answers one request.
enum ServerReply: Sendable, Equatable {
    /// Apply the effect and answer.
    case deliver
    /// Apply the effect, then lose the response.
    case deliverAndDropResponse
    /// Answer success with the key, but the effect does not take hold (a server that loses it afterwards).
    case acknowledgeWithoutEffect
    /// Fail before the effect, with this class.
    case failBeforeDelivery(FailureClass)
    /// Refuse the connection, so no byte of the request is written: a connectivity failure the transport proved
    /// unsent (`RemoteFailure.notSent`).
    case refuseConnection
    /// Reject with this error code.
    case reject(String)
    /// Fail before the effect with a reason the kind knows (`RemoteFailure.needsUser`).
    case needUser(ParkReason)
}

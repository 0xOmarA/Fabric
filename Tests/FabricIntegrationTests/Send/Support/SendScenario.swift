import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestHarness
import FabricWork
import Foundation

/// The server's view of a room for the send tests' oracles: tuwunel's own history, read with `/messages` as Alice (or the
/// operator, for the admin room) and paged to the start (DC 20.2: exactly once, in queue order, identical transaction IDs).
extension EngineFixture {
    /// Every event of `room` the server holds, oldest first.
    func history(of room: RoomId) async throws -> [ServerEvent] {
        try await history(of: room, as: net.alice)
    }

    /// Every event of `room` the server holds, oldest first, read as `reader` (a member of the room: the server's
    /// operator for its admin room, which Alice never joins).
    func history(of room: RoomId, as reader: TestAccount) async throws -> [ServerEvent] {
        var collected: [ServerEvent] = []
        var from: String?
        repeat {
            var query = ["dir": "b", "limit": "100"]
            if let from {
                query["from"] = from
            }
            let response = try await net.instance.request(
                RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(room.rawValue)/messages", query: query), as: reader
            ).requiring(status: 200..<300, path: "messages")
            let root = try response.document().root
            collected += try root.member("chunk").elements().map { try ServerEvent(json: $0) }
            from = try root.decodeIfPresent(String.self, at: "end")
        } while from != nil
        return collected.reversed()
    }

    /// The events Alice sent into `room` of `type`, oldest first.
    func sent(_ type: String, in room: RoomId) async throws -> [ServerEvent] {
        try await history(of: room).filter { $0.sender == alice && $0.type == type }
    }

    /// The rooms Alice is joined to, as the server reports them.
    func joinedRooms() async throws -> [String] {
        let response = try await net.instance.request(RawAdminRequest(method: .get, path: "/_matrix/client/v3/joined_rooms"), as: net.alice)
            .requiring(status: 200..<300, path: "joined_rooms")
        return try response.document().root.decode([String].self, at: "joined_rooms")
    }

    /// The members the server reports joined to `room`.
    func joinedMembers(of room: RoomId) async throws -> Set<String> {
        let response = try await net.instance.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(room.rawValue)/joined_members"), as: net.alice
        ).requiring(status: 200..<300, path: "joined_members")
        return Set(try response.document().root.member("joined").members().map(\.key.rawValue))
    }

    /// The bytes the server serves for `uri`.
    func download(_ uri: MxcUri) async throws -> Data {
        let response = try await net.instance.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v1/media/download/\(uri.server.rawValue)/\(uri.mediaId)"), as: net.alice
        ).requiring(status: 200..<300, path: "download")
        return response.body
    }
}

/// One event as the server serves it.
struct ServerEvent: Sendable, Equatable {
    /// Its ID.
    let id: String
    /// Its type.
    let type: String
    /// Its sender.
    let sender: UserId
    /// Its content.
    let content: JSONValue
    /// `unsigned.transaction_id`, on Alice's own events.
    let transaction: String?

    /// Decodes one event of a `/messages` chunk.
    init(json: JSONView) throws {
        id = try json.decode(String.self, at: "event_id")
        type = try json.decode(String.self, at: "type")
        sender = try json.decode(UserId.self, at: "sender")
        content = try json.member("content").value()
        transaction = try json["unsigned"]?.decodeIfPresent(String.self, at: "transaction_id")
    }

    /// The content's `body`, when it has a string one.
    var body: String? {
        guard case .object(let object) = content, case .string(let text) = object["body"] else {
            return nil
        }
        return text
    }
}

/// Commands the send tests submit.
extension SendRoomEventCommand {
    /// A text message into `room` with a fresh transaction ID.
    static func text(_ body: String, in room: RoomId) throws -> SendRoomEventCommand {
        SendRoomEventCommand(
            room: room, transaction: .generate(), eventType: try EventType("m.room.message"),
            content: JSONObject(members: [JSONObject.Member(key: "msgtype", value: "m.text"), JSONObject.Member(key: "body", value: .string(body))]))
    }
}

/// Reads of Alice's store the send tests assert on.
extension SendOwner {
    /// Syncs until the store shows Alice joined to every room of `rooms`.
    func awaitJoin(_ rooms: RoomId...) async throws {
        try await running { _ in
            try await eventually("Alice's joins are observed", timeout: .seconds(60)) {
                try await read { snapshot throws(StoreFailure) in
                    for room in rooms where try EngineProbes.ownMembership(of: room, snapshot) != 1 {
                        return false
                    }
                    return true
                }
            }
        }
    }

    /// The phase of `transaction`'s row, or `nil` once the row is gone.
    func phase(_ transaction: TransactionId) async throws -> OutgoingPhase? {
        guard case .found(let record) = try await outgoing(transaction) else {
            return nil
        }
        return record.phase
    }

    /// Waits until `transaction`'s row satisfies `condition` (a missing row passes `nil`).
    func waitForPhase(
        _ transaction: TransactionId, _ what: String, timeout: Duration = .seconds(60), _ condition: @escaping @Sendable (OutgoingPhase?) -> Bool
    ) async throws {
        try await eventually(what, timeout: timeout) { condition(try await phase(transaction)) }
    }

    /// Waits until `intent` settled and returns how: the store is polled rather than the engine's handle, so a
    /// test that times out stops its engines instead of waiting on a handle that resolves only when they stop.
    func settled(_ intent: IntentID, _ what: String, timeout: Duration = .seconds(60)) async throws -> IntentSettlement {
        try await eventuallyFinds(what, timeout: timeout) { () async throws -> IntentSettlement? in
            switch try await self.intent(intent) {
            case .noRow: return .gone
            case .found(let header):
                switch header.state {
                case .succeeded: return .succeeded
                case .failed: return .failed
                case .parked: return .parked
                case .cancelled: return .gone
                case .pending, .awaitingObservation: return nil
                }
            }
        }
    }

    /// The decoded payload of the send whose row is `transaction`.
    func payload(of transaction: TransactionId) async throws -> SendRoomEventPayload? {
        guard case .found(let record) = try await outgoing(transaction), case .found(let payload) = try await sendPayload(record.intent) else {
            return nil
        }
        return payload
    }
}

/// What nio reads back from a room's history.
extension NioPeer {
    /// The latest messages of `room` as nio pages them back (`/messages`), decrypting what it holds keys for; a
    /// room joined after an event was sent shows it here even when the join's sync timeline left it out.
    func messages(in room: RoomId) async throws -> [NioMessage] {
        let page = try await peer.send("room_messages", ["room": .string(room.rawValue), "limit": 100])
        return try page.member("events").elements().compactMap { event in
            guard let value = event["body"], !value.isNull, let body = try? value.string() else {
                return nil
            }
            return NioMessage(body: body, decrypted: try event.decode(Bool.self, at: "decrypted"))
        }
    }
}

/// One message nio read back.
struct NioMessage: Sendable, Equatable {
    /// Its body.
    let body: String
    /// Whether nio decrypted it.
    let decrypted: Bool
}

/// How an intent ended, as the store shows it.
enum IntentSettlement: Sendable, Equatable {
    /// Succeeded and kept for display.
    case succeeded
    /// Failed for good.
    case failed
    /// Parked for the user.
    case parked
    /// Its row is gone: succeeded and deleted, or cancelled.
    case gone
}

/// Whether a phase is `sent`.
func isSent(_ phase: OutgoingPhase?) -> Bool {
    guard case .sent = phase else {
        return false
    }
    return true
}

import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// Another client of a user, talking to tuwunel directly (not through the app's proxy): a second device of the app's
/// own user or another user. The receipt, read-marker, typing and presence capability tests drive the other side of
/// the room with it, so what the app shows comes only from what the server tells the app.
struct ServerSide: Sendable {
    /// The account whose access token the requests carry.
    let account: TestAccount
    /// The server's HTTP client.
    private let http: HarnessHTTP

    /// A client of `account` at `server`.
    init(_ account: TestAccount, at server: URL) {
        self.account = account
        http = HarnessHTTP(baseURL: server)
    }

    /// Creates a private room inviting `users`; returns its ID.
    func createRoom(inviting users: [UserId]) async throws -> RoomId {
        let created = try await request(
            .post, "/createRoom", ["preset": "private_chat", "invite": .array(users.map { .string($0.rawValue) })], "createRoom")
        return try RoomId(try created.document().root.decode(String.self, at: "room_id"))
    }

    /// Joins `room`.
    func join(_ room: RoomId) async throws {
        _ = try await request(.post, "/rooms/\(Self.segment(room.rawValue))/join", [:], "join")
    }

    /// Sends a text message into `room`; returns its event ID.
    func send(_ body: String, in room: RoomId) async throws -> EventId {
        let sent = try await request(
            .put, "/rooms/\(Self.segment(room.rawValue))/send/m.room.message/\(UUID().uuidString)", ["msgtype": "m.text", "body": .string(body)],
            "send")
        return try EventId(try sent.document().root.decode(String.self, at: "event_id"))
    }

    /// Sends a text reply in the thread of `root` in `room`; returns its event ID.
    func sendThreadReply(_ body: String, root: EventId, in room: RoomId) async throws -> EventId {
        let sent = try await request(
            .put, "/rooms/\(Self.segment(room.rawValue))/send/m.room.message/\(UUID().uuidString)",
            [
                "msgtype": "m.text", "body": .string(body),
                "m.relates_to": ["rel_type": "m.thread", "event_id": .string(root.rawValue), "is_falling_back": true],
            ], "send")
        return try EventId(try sent.document().root.decode(String.self, at: "event_id"))
    }

    /// The user's own public `m.read` receipts in `room` as a full `/sync` of this client shows them: for each event a
    /// receipt names, its `thread_id` (`unthreaded` when the receipt carries none).
    func ownReadReceipts(in room: RoomId, type: String = "m.read") async throws -> [EventId: ServedThread] {
        let answer = try await http.send(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/sync", query: ["timeout": "0"]), bearer: account.accessToken
        ).requiring(status: 200..<300, path: "sync")
        let joined = try answer.document().root.member("rooms").member("join")
        guard let entry = try joined.members().first(where: { $0.key == JSONKey(room.rawValue) }) else {
            return [:]
        }
        var found: [EventId: ServedThread] = [:]
        for event in try entry.value.member("ephemeral").member("events").elements() where try event.decode(String.self, at: "type") == "m.receipt" {
            for receipted in try event.member("content").members() {
                guard let read = try receipted.value.members().first(where: { $0.key == JSONKey(type) }),
                    let own = try read.value.members().first(where: { $0.key == JSONKey(account.userID.rawValue) })
                else {
                    continue
                }
                let thread = try own.value.decodeIfPresent(String.self, at: "thread_id")
                found[try EventId(receipted.key.rawValue)] = thread.map(ServedThread.named) ?? .unthreaded
            }
        }
        return found
    }

    /// Sets only the fully-read marker of `room` at `event` (`POST /read_markers` with `m.fully_read` alone).
    func setFullyRead(_ event: EventId, in room: RoomId) async throws {
        _ = try await request(.post, "/rooms/\(Self.segment(room.rawValue))/read_markers", ["m.fully_read": .string(event.rawValue)], "read_markers")
    }

    /// The event the user's `m.fully_read` marker of `room` names on the server (`GET .../account_data/m.fully_read`).
    func fullyRead(in room: RoomId) async throws -> EventId {
        let path = "/user/\(Self.segment(account.userID.rawValue))/rooms/\(Self.segment(room.rawValue))/account_data/m.fully_read"
        let answer = try await http.send(RawAdminRequest(method: .get, path: "/_matrix/client/v3" + path), bearer: account.accessToken)
            .requiring(status: 200..<300, path: "account_data")
        return try EventId(try answer.document().root.decode(String.self, at: "event_id"))
    }

    /// Posts an unthreaded public `m.read` receipt at `event` of `room`.
    func postReadReceipt(_ event: EventId, in room: RoomId) async throws {
        _ = try await request(.post, "/rooms/\(Self.segment(room.rawValue))/receipt/m.read/\(Self.segment(event.rawValue))", [:], "receipt")
    }

    /// Says the user is typing in `room` (for 30 s at most) or stopped.
    func setTyping(_ typing: Bool, in room: RoomId) async throws {
        let body: JSONValue = typing ? ["typing": true, "timeout": 30_000] : ["typing": false]
        _ = try await request(
            .put, "/rooms/\(Self.segment(room.rawValue))/typing/\(Self.segment(account.userID.rawValue))", body, "typing")
    }

    /// Sets the user's presence to `state` with the status message `status`.
    func setPresence(_ state: String, status: String) async throws {
        _ = try await request(
            .put, "/presence/\(Self.segment(account.userID.rawValue))/status", ["presence": .string(state), "status_msg": .string(status)],
            "presence")
    }

    /// The presence the server reports for `user` (`GET /presence/{userId}/status`): its state and status message.
    func presence(of user: UserId) async throws -> ServedPresence {
        let answer = try await http.send(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/presence/\(Self.segment(user.rawValue))/status"), bearer: account.accessToken
        ).requiring(status: 200..<300, path: "presence")
        let root = try answer.document().root
        return ServedPresence(state: try root.decode(String.self, at: "presence"), status: try root.decodeIfPresent(String.self, at: "status_msg"))
    }

    /// Sends one client-server request under `/_matrix/client/v3` and requires a 2xx answer.
    private func request(_ method: HTTPMethod, _ path: String, _ body: JSONValue, _ name: String) async throws -> RawJSONResponse {
        try await http.send(RawAdminRequest(method: method, path: "/_matrix/client/v3" + path, body: body), bearer: account.accessToken)
            .requiring(status: 200..<300, path: name)
    }

    /// `text` as one path segment.
    private static func segment(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))) ?? text
    }
}

/// A user's presence as the server answers it.
struct ServedPresence: Sendable, Equatable {
    /// `presence`.
    let state: String
    /// `status_msg`, when the server sent one.
    let status: String?
}

/// The `thread_id` of a receipt as the server serves it.
enum ServedThread: Sendable, Equatable {
    /// No `thread_id`.
    case unthreaded
    /// This `thread_id` (`main` or a root's ID).
    case named(String)
}

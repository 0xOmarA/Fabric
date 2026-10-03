import FabricCore
import FabricJSON
import FabricProtocol
import FabricTestHarness
import Foundation

/// The tuwunel side of the relations differential tests (DC 20.2): a version 11 room where alice acts
/// through nio and bob and carol through raw requests with their own tokens, and the reads the oracle
/// takes from tuwunel (`/messages`, `/event` with bundled edits, `/relations`).
struct RelationsInteropScenario {
    /// The server, with edits and references bundled.
    let instance: TuwunelInstance
    /// Alice's account; alice owns the Fabric store.
    let alice: TestAccount
    /// Alice's nio client.
    let nio: NioPeer
    /// Bob.
    let bob: TestAccount
    /// Carol.
    let carol: TestAccount
    /// The room.
    let room: RoomId

    /// Registers the users, creates the room through nio and lets bob and carol join it.
    static func start(instance: TuwunelInstance) async throws -> RelationsInteropScenario {
        let alice = try await instance.registerUser(prefix: "alice")
        let bob = try await instance.registerUser(prefix: "bob")
        let carol = try await instance.registerUser(prefix: "carol")
        let nio = try await NioPeer.start(account: alice, homeserver: instance.baseURL)
        try await nio.syncOnce()
        let created = try await nio.peer.send(
            "create_room", ["room_version": "11", "invite": [.string(bob.userID.rawValue), .string(carol.userID.rawValue)]])
        let room = try created.decode(RoomId.self, at: "room_id")
        for member in [bob, carol] {
            let path = "/_matrix/client/v3/rooms/\(segment(room.rawValue))/join"
            _ = try await instance.request(RawAdminRequest(method: .post, path: path, body: [:]), as: member).requiring(status: 200..<300, path: path)
        }
        try await nio.syncOnce()
        return RelationsInteropScenario(instance: instance, alice: alice, nio: nio, bob: bob, carol: carol, room: room)
    }

    /// Sends an event as `account`: through nio for alice, through a raw request for the others. A short
    /// pause first keeps `origin_server_ts` strictly increasing, so tuwunel's stream order and the spec's
    /// timestamp order agree.
    func send(_ type: String, _ content: JSONValue, as account: TestAccount) async throws -> EventId {
        try await Task.sleep(for: .milliseconds(5))
        if account == alice {
            let result = try await nio.peer.send("send_event", ["room": .string(room.rawValue), "type": .string(type), "content": content])
            return try result.decode(EventId.self, at: "event_id")
        }
        let path = "/_matrix/client/v3/rooms/\(Self.segment(room.rawValue))/send/\(Self.segment(type))/\(UUID().uuidString)"
        return try await instance.request(RawAdminRequest(method: .put, path: path, body: content), as: account)
            .requiring(status: 200..<300, path: path).document().root.decode(EventId.self, at: "event_id")
    }

    /// Redacts `event` as `account`.
    func redact(_ event: EventId, as account: TestAccount) async throws -> EventId {
        try await Task.sleep(for: .milliseconds(5))
        if account == alice {
            let result = try await nio.peer.send("redact", ["room": .string(room.rawValue), "event_id": .string(event.rawValue)])
            return try result.decode(EventId.self, at: "event_id")
        }
        let path = "/_matrix/client/v3/rooms/\(Self.segment(room.rawValue))/redact/\(Self.segment(event.rawValue))/\(UUID().uuidString)"
        return try await instance.request(RawAdminRequest(method: .put, path: path, body: [:]), as: account)
            .requiring(status: 200..<300, path: path).document().root.decode(EventId.self, at: "event_id")
    }

    /// Every event of the room in server order, as tuwunel serves it to alice.
    func timeline() async throws -> JSONDocument {
        let path = "/_matrix/client/v3/rooms/\(Self.segment(room.rawValue))/messages"
        return try await instance.request(RawAdminRequest(method: .get, path: path, query: ["dir": "f", "limit": "500"]), as: alice)
            .requiring(status: 200..<300, path: path).document()
    }

    /// One event as tuwunel serves it to alice, with its bundled aggregations.
    func event(_ event: EventId) async throws -> JSONDocument {
        let path = "/_matrix/client/v3/rooms/\(Self.segment(room.rawValue))/event/\(Self.segment(event.rawValue))"
        return try await instance.request(RawAdminRequest(method: .get, path: path), as: alice).requiring(status: 200..<300, path: path).document()
    }

    /// The events relating to `target` with `relationType`, as tuwunel's relations endpoint lists them.
    func relations(of target: EventId, type relationType: String) async throws -> [EventId] {
        let path = "/_matrix/client/v1/rooms/\(Self.segment(room.rawValue))/relations/\(Self.segment(target.rawValue))/\(Self.segment(relationType))"
        let document = try await instance.request(RawAdminRequest(method: .get, path: path, query: ["limit": "500"]), as: alice)
            .requiring(status: 200..<300, path: path).document()
        return try document.root.member("chunk").elements().map { try $0.decode(EventId.self, at: "event_id") }
    }

    /// One percent-encoded path segment.
    static func segment(_ text: String) -> String {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? text
    }
}

/// Feeds the store the served events it has not seen yet, one commit per call.
struct ServedEventFeed {
    /// The event IDs already handed to the store.
    private var seen: Set<EventId> = []
    /// The next commit number.
    private var commit: Int64 = 0

    /// An empty feed.
    init() {}

    /// Hands the store every served event of `document` it has not seen, in server order.
    mutating func deliver(_ document: JSONDocument, to store: RelationsInteropStore, room: RoomId) async throws {
        let fresh = try document.root.member("chunk").elements().filter { view in
            seen.insert(try view.decode(EventId.self, at: "event_id")).inserted
        }
        try await deliver(fresh, to: store, room: room)
    }

    /// Hands the store `views` as they are, in one commit.
    mutating func deliver(_ views: [JSONView], to store: RelationsInteropStore, room: RoomId) async throws {
        commit += 1
        for view in views {
            seen.insert(try view.decode(EventId.self, at: "event_id"))
        }
        try await store.ingest(views, room: room, rules: KnownRoomVersion.v11.rules, commit: commit)
    }
}

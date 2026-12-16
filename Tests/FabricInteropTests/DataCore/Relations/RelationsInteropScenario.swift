import FabricCore
import FabricJSON
import FabricProtocol
import FabricTestHarness
import Foundation
import Synchronization

/// The tuwunel side of the relations differential tests (DC 20.2): a version 11 room nio creates for alice, where
/// alice, bob and carol send through an application service that acts as each of them and sets every event's
/// `origin_server_ts` (`ts`, honoured for an application service) to the room's creation plus one second per event
/// sent, so timestamp order and tuwunel's stream order agree without waiting; redactions go through nio or raw
/// requests with the users' own tokens; and the reads the oracle takes from tuwunel (`/messages`, `/event` with
/// bundled edits, `/relations`).
struct RelationsInteropScenario {
    /// The token of the application service the relations server installs.
    static let serviceToken = "fabric-relations-as-token"

    /// The relations tests' server: edits and references bundled, and an application service that may act as any of
    /// its users (no bridge listens at its URL; tuwunel's transactions to it fail and change nothing the tests read).
    static func variant() throws -> InstanceVariant {
        guard let url = URL(string: "http://127.0.0.1:9") else {
            throw RelationsScenarioError.invalidServiceURL
        }
        let service = AppserviceRegistration(
            id: "massager", url: url, protocols: [], senderLocalpart: "massager", asToken: serviceToken,
            users: .shared(regex: #"@.*:fabric\.test"#))
        return InstanceVariant(suite: "relations", configuration: .init(bundling: .editsAndReferences, appservice: .registered(service)))
    }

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
    /// The timestamps the scenario gave the events it sent.
    let stamps: SentStamps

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
        let scenario = RelationsInteropScenario(
            instance: instance, alice: alice, nio: nio, bob: bob, carol: carol, room: room, stamps: SentStamps(created: 0))
        let creation = try scenario.servedTimestamps(in: try await scenario.timeline()).first { $0.type == "m.room.create" }
        guard let creation else {
            throw RelationsScenarioError.noCreateEvent
        }
        return RelationsInteropScenario(
            instance: instance, alice: alice, nio: nio, bob: bob, carol: carol, room: room, stamps: SentStamps(created: creation.timestamp))
    }

    /// Sends an event as `account` through the application service, stamped one second after the previous event the
    /// scenario sent (the first one second after the room's creation), and records the stamp.
    func send(_ type: String, _ content: JSONValue, as account: TestAccount) async throws -> EventId {
        let timestamp = stamps.next()
        let path = "/_matrix/client/v3/rooms/\(Self.segment(room.rawValue))/send/\(Self.segment(type))/\(UUID().uuidString)"
        let service = TestAccount(userID: account.userID, deviceID: account.deviceID, accessToken: Self.serviceToken, password: account.password)
        let event = try await instance.request(
            RawAdminRequest(method: .put, path: path, query: ["user_id": account.userID.rawValue, "ts": String(timestamp)], body: content), as: service
        ).requiring(status: 200..<300, path: path).document().root.decode(EventId.self, at: "event_id")
        stamps.record(event, at: timestamp)
        return event
    }

    /// Redacts `event` as `account`.
    func redact(_ event: EventId, as account: TestAccount) async throws -> EventId {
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

    /// The `origin_server_ts` of every event of `document`'s `chunk`, as served, in server order.
    func servedTimestamps(in document: JSONDocument) throws -> [ServedStamp] {
        try document.root.member("chunk").elements().map { view in
            ServedStamp(
                event: try view.decode(EventId.self, at: "event_id"), type: try view.decode(String.self, at: "type"),
                timestamp: try view.decode(Int64.self, at: "origin_server_ts"))
        }
    }

    /// The events the scenario sent, in the order it sent them, each with the `origin_server_ts` tuwunel serves for
    /// it now (`0` for one the timeline does not list): equal to `stamps.all` when tuwunel kept every stamp given.
    func servedStampsOfSentEvents() async throws -> [SentStamp] {
        let served = try servedTimestamps(in: try await timeline())
        return stamps.all.map { sent in
            SentStamp(event: sent.event, timestamp: served.first { $0.event == sent.event }?.timestamp ?? 0)
        }
    }

    /// One percent-encoded path segment.
    static func segment(_ text: String) -> String {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? text
    }
}

/// The `origin_server_ts` the scenario gave each event it sent: the room's creation plus one second per event.
final class SentStamps: Sendable {
    /// The room's creation timestamp.
    let created: Int64
    /// The stamps given so far, in order.
    private let given = Mutex<[SentStamp]>([])

    /// No stamp given yet, counting from `created`.
    init(created: Int64) {
        self.created = created
    }

    /// Every stamp given so far, in the order the events were sent.
    var all: [SentStamp] {
        given.withLock { $0 }
    }

    /// The stamp of the next event: one second after the last one given.
    func next() -> Int64 {
        given.withLock { created + 1_000 * Int64($0.count + 1) }
    }

    /// Records that `event` was sent with `timestamp`.
    func record(_ event: EventId, at timestamp: Int64) {
        given.withLock { $0.append(SentStamp(event: event, timestamp: timestamp)) }
    }
}

/// One event the scenario sent and the timestamp it gave it.
struct SentStamp: Sendable, Hashable {
    /// The event.
    let event: EventId
    /// Its `origin_server_ts`.
    let timestamp: Int64
}

/// One served event's type and `origin_server_ts`.
struct ServedStamp: Sendable, Hashable {
    /// The event.
    let event: EventId
    /// Its type.
    let type: String
    /// Its `origin_server_ts`.
    let timestamp: Int64
}

/// Why the scenario could not start.
enum RelationsScenarioError: Error {
    /// tuwunel served no `m.room.create` in the room's timeline.
    case noCreateEvent
    /// The application service's URL literal did not parse.
    case invalidServiceURL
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

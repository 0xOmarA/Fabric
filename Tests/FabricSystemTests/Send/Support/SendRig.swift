import FabricAPI
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricTestHarness
import FabricTestServer
import FabricWork
import Foundation

/// The send pipeline of a production app host on a `HostRig` (docs/TESTING.md 2, "Processes" and "Servers"; DC 12.4,
/// EI 1.17): Alice's account signed in and owned by an app member, its commands submitted through the host's control
/// lines as the window submits them, and the room's other members `InProcessPeer`s or an `InteropDevice` on the rig's
/// `MemoryHomeserver`. Every request is a tracked wait of the member that sent it and the member's clocks are manual,
/// so `settle()` returns once the whole rig, the server's routes included, has done everything the last stimulus asked
/// for, with no wall-clock wait, and the rig's self-check finds any work after it.
struct SendRig: Sendable {
    /// The rig.
    let rig: HostRig
    /// The app member that owns Alice's account.
    let app: RigHost
    /// Alice's account at the server and in the root.
    let alice: RigAccount

    /// Runs `body` on a fresh rig named `name` whose app member owns Alice's account and has settled.
    static func with<Result: Sendable>(named name: String, _ body: (SendRig) async throws -> Result) async throws -> Result {
        try await HostRig.with(named: name) { rig in
            let app = try await rig.launch(.app)
            let alice = try await rig.signIn("alice", through: app)
            _ = try await app.waitForOwning(alice.key)
            try await rig.time.settle()
            return try await body(SendRig(rig: rig, app: app, alice: alice))
        }
    }

    /// The server's stateful routes.
    var model: ServerModel { rig.model }

    /// The server.
    var server: MemoryHomeserver { rig.server }

    /// Returns once the rig settled after the last stimulus (`RigTime.settle()`): Alice's host and the server at one
    /// moment, as a fixpoint. Settling Alice's host alone returns while a request of hers is still on the wire (a wait
    /// only the server ends), so a membership change she submitted could reach the server after the test's next call
    /// to it (a peer's join before her invite).
    func settle() async throws {
        try await rig.time.settle()
    }

    /// Submits a `submit` line's form (`send`, `membership`, `createRoom`) for Alice's account and returns its answer.
    @discardableResult
    func submit(_ form: [String: JSONValue]) async throws -> JSONView {
        var arguments = form
        arguments["account"] = .string(alice.key.rawValue)
        return try await app.command("submit", .object(JSONObject(members: arguments.map { JSONObject.Member(key: JSONKey($0.key), value: $0.value) })))
    }

    /// Submits `payload` as the window would, as a raw command of its kind and current version, on `room`'s lane when
    /// given and independent otherwise.
    func submit<Payload: CommandPayload>(raw payload: Payload, room: RoomId? = nil) async throws {
        var raw: [String: JSONValue] = [
            "kind": .string(Payload.kind.rawValue), "payloadVersion": .number(JSONNumber(Payload.payloadVersions.current)),
            "payload": payload.jsonValue(),
        ]
        raw["room"] = room.map { .string($0.rawValue) }
        try await submit(["raw": .object(JSONObject(members: raw.map { JSONObject.Member(key: JSONKey($0.key), value: $0.value) }))])
    }

    /// Submits a text message of `body` into `room`.
    func send(_ body: String, in room: RoomId) async throws {
        try await submit(["send": ["room": .string(room.rawValue), "body": .string(body)]])
    }

    /// Submits the membership change `action` (`join`, `kick`, `invite`) of `user` in `room`.
    func membership(_ action: String, in room: RoomId, user: UserId? = nil) async throws {
        var form: [String: JSONValue] = ["room": .string(room.rawValue), "action": .string(action)]
        form["user"] = user.map { .string($0.rawValue) }
        try await submit(["membership": .object(JSONObject(members: form.map { JSONObject.Member(key: JSONKey($0.key), value: $0.value) }))])
    }

    /// The host's probe `name` of Alice's account, about `room` when given.
    func probe(_ name: String, room: RoomId? = nil, events: [EventId] = []) async throws -> JSONView {
        var arguments: [String: JSONValue] = ["account": .string(alice.key.rawValue), "probe": .string(name)]
        arguments["room"] = room.map { .string($0.rawValue) }
        if !events.isEmpty {
            arguments["events"] = .array(events.map { .string($0.rawValue) })
        }
        return try await app.command("probe", .object(JSONObject(members: arguments.map { JSONObject.Member(key: JSONKey($0.key), value: $0.value) })))
    }

    /// Alice's room-event `PUT`s into `room` the server received, in order: the event type and the body's Megolm session.
    func puts(in room: RoomId) -> [ServedRoomEvent] {
        let prefix = "/_matrix/client/v3/rooms/\(RigPath.segment(room.rawValue))/send/"
        return server.exchanges.compactMap { exchange -> ServedRoomEvent? in
            let request = exchange.request
            guard request.method == .put, request.path.hasPrefix(prefix), request.caller == .bearer(alice.user.accessToken) else {
                return nil
            }
            let type = String(request.path.dropFirst(prefix.count).prefix { $0 != "/" })
            var session: String?
            if case .parsed(let document) = request.body.json {
                session = try? document.root.decode(String.self, at: "session_id")
            }
            return ServedRoomEvent(type: type, session: session)
        }
    }

    /// How many `/sync` requests of Alice's host the server received so far.
    var syncs: Int {
        server.exchanges.filter { $0.request.path == "/_matrix/client/v3/sync" && $0.request.caller == .bearer(alice.user.accessToken) }.count
    }

    /// How many requests the server received whose path is under `prefix` and ends with `suffix`.
    func requests(_ method: FabricAPI.HTTPMethod, under prefix: String, ending suffix: String) -> Int {
        server.exchanges.filter { $0.request.method == method && $0.request.path.hasPrefix(prefix) && $0.request.path.hasSuffix(suffix) }.count
    }

    /// One client-server request as `account` straight to the server; the answer's JSON, which must be a 2xx.
    @discardableResult
    func call(_ method: FabricAPI.HTTPMethod, _ path: String, query: [QueryItem] = [], body: JSONValue? = [:], as account: ModelAccount) async throws -> JSONValue {
        let request = ServerRequest(
            method, "/_matrix/client/v3/" + path, query: query, body: body.map { .bytes($0.encoded()) } ?? .empty,
            caller: .bearer(account.accessToken))
        guard case .answered(let answer) = await server.exchange(request), (200..<300).contains(answer.status) else {
            throw SendRigFailure.refused("\(method.rawValue) \(path)")
        }
        return try JSONDocument.parse(answer.body).root.value()
    }
}

/// One of Alice's room-event `PUT`s.
struct ServedRoomEvent: Sendable, Equatable {
    /// The event type in the path.
    let type: String
    /// The `session_id` of an encrypted body.
    let session: String?
}

/// A device whose decryptions are matrix-nio's (`Tests/Peers/send/ext_send_oracle.py`): an account of the rig's server
/// model whose device keys and one-time keys nio's Olm account made and the test uploaded, which reads its to-device
/// messages and the room's events from the server in plain requests and hands them to nio, which opens them with code
/// Fabric did not write. nio never talks to a server itself (it is logged in from the token alone), so nothing it does
/// waits on a clock.
actor InteropDevice {
    /// The device's account at the server.
    nonisolated let account: ModelAccount
    /// nio, as this device.
    private let nio: NioPeer
    /// The `next_batch` of the device's last `/sync`.
    private var since: String?
    /// Every to-device event the server delivered to the device so far, oldest first.
    private var toDevice: [JSONValue] = []
    /// The rooms the device is invited to, as its last `/sync` listed them.
    private(set) var invites: [String] = []

    /// A device of `account` that publishes nio's keys at the server and has run its initial `/sync`.
    init(_ account: ModelAccount, on rig: SendRig) async throws {
        self.account = account
        let folder = HarnessEnvironment.current.peersDirectory.appending(path: "send", directoryHint: .isDirectory)
        guard let homeserver = URL(string: HostRig.homeserver) else {
            throw SendRigFailure.badURL
        }
        nio = try await NioPeer.start(
            account: TestAccount(
                userID: account.userId, deviceID: account.deviceId, accessToken: account.accessToken.revealForAuthorizationHeader(), password: ""),
            homeserver: homeserver, extensions: [folder])
        let keys = try await nio.peer.send("ext_send_keys", [:]).value()
        try await rig.call(.post, "keys/upload", body: keys, as: account)
        _ = try await nio.peer.send("ext_send_published", [:])
        try await receive(on: rig)
    }

    /// Runs one `/sync` of the device from its last position (`timeout=0`, answered at once) and keeps what it brought.
    func receive(on rig: SendRig) async throws {
        var query = [QueryItem(name: "timeout", value: "0")]
        if let since {
            query.append(QueryItem(name: "since", value: since))
        }
        let answer = try await rig.call(.get, "sync", query: query, body: nil, as: account)
        since = answer.field("next_batch")?.textValue
        if case .array(let events)? = answer.field("to_device")?.field("events") {
            toDevice += events
        }
        if case .object(let invited)? = answer.field("rooms")?.field("invite") {
            invites = invited.keys.map(\.rawValue)
        } else {
            invites = []
        }
    }

    /// Receives what is new, then has nio open every to-device event so far and each `m.room.encrypted` event of
    /// `room` the server holds; nio's verdict per event, in timeline order.
    func open(_ room: RoomId, on rig: SendRig) async throws -> [OracleMessage] {
        try await receive(on: rig)
        let events: [JSONValue] = rig.model.timeline(of: room).filter { $0.type == "m.room.encrypted" }.map { event in
            [
                "type": "m.room.encrypted", "event_id": .string(event.eventId), "sender": .string(event.sender), "room_id": .string(room.rawValue),
                "origin_server_ts": .number(JSONNumber(MemoryHomeserver.defaultEpoch.milliseconds)), "content": event.content,
            ]
        }
        let result = try await nio.peer.send(
            "ext_send_open", ["room_id": .string(room.rawValue), "to_device": .array(toDevice), "events": .array(events)])
        return try result.decode([OracleMessage].self, at: "messages")
    }

    /// Closes nio.
    func stop() async {
        await nio.stop()
    }
}

/// nio's verdict on one encrypted event.
struct OracleMessage: Sendable, Equatable, JSONDecodable {
    /// The event.
    let eventId: String
    /// Whether nio opened it.
    let decrypted: Bool
    /// The plaintext's body, when it has one.
    let body: String?
    /// The Megolm session that encrypted it.
    let session: String?
    /// The plaintext's whole content, when nio opened it.
    let content: JSONValue?

    /// Decodes `event_id`, `decrypted`, `body`, `session_id` and `content`.
    init(json: JSONView) throws(JSONDecodingError) {
        eventId = try json.decode(String.self, at: "event_id")
        decrypted = try json.decode(Bool.self, at: "decrypted")
        body = try json.decodeIfPresent(String.self, at: "body")
        session = try json.decodeIfPresent(String.self, at: "session_id")
        content = try json["content"].flatMap { view throws(JSONDecodingError) in view.isNull ? nil : try view.value() }
    }
}

/// Why a rig request failed.
enum SendRigFailure: Error {
    /// The server refused the request, or no answer came.
    case refused(String)
    /// The rig's homeserver URL is not a URL.
    case badURL
}

/// Path segments of rig requests.
enum RigPath {
    /// `text` percent-encoded as one path segment.
    static func segment(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? text
    }
}

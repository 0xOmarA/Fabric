import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// An in-room verification a security peer runs in a direct chat with the app's user, as row D3's `PeerFlow` does
/// (`scripts/acceptance/rows_d3.py`): the request is an `m.room.message` of `msgtype` `m.key.verification.request`,
/// every later event an `m.reference` to it, each sent by nio into the encrypted room (so it arrives as
/// `m.room.encrypted` with the relation in the clear), and the SAS computed by EI's driver over vodozemac with the
/// request's event ID as the flow's ID. The app's events of the flow are read from what nio received in the room.
///
/// ```swift
/// let flow = try await RoomSas.request(from: bob, to: alice.userID, in: room)
/// // the app accepts
/// _ = try await flow.take("m.key.verification.ready", settling: app)
/// ```
@MainActor
final class RoomSas {
    /// The SAS start the peer sends, as row D3's `SAS_START`.
    static let start: JSONValue = [
        "method": "m.sas.v1", "key_agreement_protocols": ["curve25519-hkdf-sha256"], "hashes": ["sha256"],
        "message_authentication_codes": ["hkdf-hmac-sha256.v2"], "short_authentication_string": ["decimal", "emoji"],
    ]

    /// The peer that runs it.
    let peer: SecurityPeer
    /// The app's user.
    let user: UserId
    /// The direct chat.
    let room: RoomId
    /// The request's event ID: the flow's ID.
    let id: EventId
    /// The app's events of the flow a step took already.
    private var consumed: Set<String> = []

    /// A flow from its parts.
    private init(peer: SecurityPeer, user: UserId, room: RoomId, id: EventId) {
        self.peer = peer
        self.user = user
        self.room = room
        self.id = id
    }

    /// The peer asks `user` to verify in `room` (SAS only), as row D3's peer-started flow does.
    static func request(from peer: SecurityPeer, to user: UserId, in room: RoomId) async throws -> RoomSas {
        let content: JSONValue = [
            "msgtype": "m.key.verification.request", "body": .string("\(peer.user.rawValue) is asking to verify your key"),
            "from_device": .string(peer.device.rawValue), "methods": ["m.sas.v1"], "to": .string(user.rawValue),
        ]
        let sent = try await peer.nio.peer.send("send_event", ["room": .string(room.rawValue), "type": "m.room.message", "content": content])
        let id = try SecurityDecoding.decoded("the request's event") { () throws(JSONDecodingError) in try sent.decode(EventId.self, at: "event_id") }
        return RoomSas(peer: peer, user: user, room: room, id: id)
    }

    /// Sends one event of the flow into the room, as a reference to the request.
    func send(_ type: String, _ content: JSONObject) async throws {
        var members = content.members
        members.append(JSONObject.Member(key: "m.relates_to", value: ["rel_type": "m.reference", "event_id": .string(id.rawValue)]))
        _ = try await peer.nio.peer.send(
            "send_event", ["room": .string(room.rawValue), "type": .string(type), "content": .object(JSONObject(members: members))])
    }

    /// The content of the app's next event of `type` in the flow: `app` settles (its send queue sends the event into the
    /// room) until nio, syncing each time, has received it.
    func take(_ type: String, settling app: CapabilityApp) async throws -> JSONView {
        var found = unread(type, consuming: true)
        if found == nil {
            try await app.settle("the app's \(type) at \(peer.user.rawValue)'s nio", untilAsync: {
                guard (try? await peer.sync()) != nil else {
                    return false
                }
                found = unread(type, consuming: true)
                return found != nil
            })
        }
        guard let found else {
            throw HarnessFailure.malformed(what: "the app's \(type)", reason: "it did not reach the peer in \(room.rawValue)")
        }
        return found
    }

    /// The first event of `type` from the app's user in the room that refers to the request and no step took.
    private func unread(_ type: String, consuming: Bool) -> JSONView? {
        for event in peer.nio.peer.events where event.name == "room_message" || event.name == "room_event" {
            let data = event.data
            guard (try? data.decode(String.self, at: "room_id")) == room.rawValue, (try? data.decode(String.self, at: "sender")) == user.rawValue,
                let source = data["source"], (try? source.decode(String.self, at: "type")) == type, let content = source["content"],
                let relation = content["m.relates_to"], (try? relation.decode(String.self, at: "event_id")) == id.rawValue,
                let event = try? source.decode(String.self, at: "event_id"), !consumed.contains(event)
            else {
                continue
            }
            if consuming {
                consumed.insert(event)
            }
            return content
        }
        return nil
    }

    /// Runs the SAS after the app accepted the request: reads its ready, starts, reads its accept, exchanges the
    /// ephemeral keys and establishes the shared secret; the numbers the peer computed.
    func exchangeKeys(appDevice: DeviceId, settling app: CapabilityApp) async throws -> [Int] {
        _ = try await take("m.key.verification.ready", settling: app)
        guard case .object(let start) = Self.start else {
            return []
        }
        var members = start.members
        members.append(JSONObject.Member(key: "from_device", value: .string(peer.device.rawValue)))
        try await send("m.key.verification.start", JSONObject(members: members))
        _ = try await take("m.key.verification.accept", settling: app)
        let created = try await peer.nio.peer.send("ext_ei_sas_create", ["txn": .string(id.rawValue)])
        let peerKey = try SecurityDecoding.decoded("the driver's SAS key") { () throws(JSONDecodingError) in try created.decode(String.self, at: "key") }
        try await send("m.key.verification.key", JSONObject(members: [JSONObject.Member(key: "key", value: .string(peerKey))]))
        let appKeyEvent = try await take("m.key.verification.key", settling: app)
        let appKey = try SecurityDecoding.decoded("the app's SAS key") { () throws(JSONDecodingError) in try appKeyEvent.decode(String.self, at: "key") }
        _ = try await peer.nio.peer.send("ext_ei_sas_establish", ["txn": .string(id.rawValue), "key": .string(appKey)])
        let codes = try await peer.nio.peer.send(
            "ext_ei_sas_codes",
            [
                "txn": .string(id.rawValue), "starter": .array([.string(peer.user.rawValue), .string(peer.device.rawValue), .string(peerKey)]),
                "accepter": .array([.string(user.rawValue), .string(appDevice.rawValue), .string(appKey)]),
            ])
        return try SecurityDecoding.decoded("the driver's SAS numbers") { () throws(JSONDecodingError) in
            try codes.decode([Int64].self, at: "decimals").map(Int.init)
        }
    }

    /// Sends the peer's MAC over `keys` (key ID and unpadded Base64 value) to `appDevice`, then its done.
    func sendMacAndDone(_ keys: [(id: String, value: String)], appDevice: DeviceId) async throws {
        let mac = try await peer.nio.peer.send(
            "ext_ei_sas_mac",
            [
                "txn": .string(id.rawValue), "sender": .array([.string(peer.user.rawValue), .string(peer.device.rawValue)]),
                "receiver": .array([.string(user.rawValue), .string(appDevice.rawValue)]),
                "keys": .array(keys.map { .array([.string($0.id), .string($0.value)]) }),
            ])
        let content = try SecurityDecoding.decoded("the driver's MAC") { () throws(JSONDecodingError) in
            try mac.member("content").members().filter { $0.key.rawValue != "transaction_id" }.map { member throws(JSONDecodingError) in
                JSONObject.Member(key: member.key, value: try member.value.value())
            }
        }
        try await send("m.key.verification.mac", JSONObject(members: content))
        try await send("m.key.verification.done", JSONObject())
    }

    /// Cancels the flow with `code`, as the peer's user would.
    func cancel(code: String) async throws {
        try await send(
            "m.key.verification.cancel",
            JSONObject(members: [JSONObject.Member(key: "code", value: .string(code)), JSONObject.Member(key: "reason", value: "Cancelled by the user")]))
    }
}

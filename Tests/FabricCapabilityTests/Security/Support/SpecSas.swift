import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// A SAS a security peer's EI driver speaks itself (`Tests/Peers/EI/ext_ei_verify.py`: the spec's to-device messages
/// over vodozemac's `Sas`, the `hkdf-hmac-sha256.v2` MAC), apart from nio's own legacy SAS, which MACs only the device
/// key: this one MACs every key the test names, so a peer can MAC its user's master key as a cross-signed client does
/// (EI 1.24: the master key counts as verified only when it was MACed). The peer starts it without a request, to one
/// device of the other user, as nio's SAS does.
///
/// Each step reads what the other side sent by syncing the peer once, without waiting: the test settles the app to the
/// screen that follows the app's message before the step, so the message is at the server by then.
///
/// ```swift
/// let sas = try await SpecSas.start(from: bob, to: alice.userID, device: mac)
/// // the app accepts
/// try await sas.sendKey()
/// // the app compares
/// let numbers = try await sas.numbers()
/// try await sas.sendMac([("ed25519:\(bob.device.rawValue)", deviceKey), ("ed25519:\(master)", master)])
/// // the app confirms
/// let accepted = try await sas.theirMacAccepted(expecting: [("ed25519:\(mac.rawValue)", macKey)])
/// ```
@MainActor
final class SpecSas {
    /// The peer that speaks it.
    let peer: SecurityPeer
    /// The other side's user.
    let user: UserId
    /// The other side's device.
    let device: DeviceId
    /// The flow's transaction.
    let txn: String
    /// The start the peer sent.
    private let start: JSONValue
    /// The to-device events of the flow the peer read so far and no step used yet.
    private var unread: [CapturedToDevice] = []
    /// The other side's commitment, from its accept.
    private var commitment: String?
    /// The peer's ephemeral public key.
    private var ownKey: String?

    /// A flow from its parts.
    private init(peer: SecurityPeer, user: UserId, device: DeviceId, txn: String, start: JSONValue) {
        self.peer = peer
        self.user = user
        self.device = device
        self.txn = txn
        self.start = start
    }

    /// The peer sends a request-less `m.key.verification.start` (`m.sas.v1`, the v2 MAC only) to `device` of `user`.
    static func start(from peer: SecurityPeer, to user: UserId, device: DeviceId) async throws -> SpecSas {
        let txn = UUID().uuidString
        let start: JSONValue = [
            "transaction_id": .string(txn), "from_device": .string(peer.device.rawValue), "method": "m.sas.v1",
            "key_agreement_protocols": ["curve25519-hkdf-sha256"], "hashes": ["sha256"], "message_authentication_codes": ["hkdf-hmac-sha256.v2"],
            "short_authentication_string": ["decimal", "emoji"],
        ]
        let sas = SpecSas(peer: peer, user: user, device: device, txn: txn, start: start)
        try await sas.send("m.key.verification.start", start)
        return sas
    }

    /// Reads the other side's accept, keeping its commitment, and sends the peer's ephemeral key.
    func sendKey() async throws {
        commitment = try await take("m.key.verification.accept").decode(String.self, at: "commitment")
        let created = try await peer.nio.peer.send("ext_ei_sas_create", ["txn": .string(txn)])
        let key = try SecurityDecoding.decoded("the driver's SAS key") { () throws(JSONDecodingError) in try created.decode(String.self, at: "key") }
        ownKey = key
        try await send("m.key.verification.key", ["transaction_id": .string(txn), "key": .string(key)])
    }

    /// Reads the other side's ephemeral key, which must match its commitment, establishes the shared secret and answers
    /// the three numbers the peer shows; throws when the key does not match the commitment.
    func numbers() async throws -> [Int] {
        guard let commitment, let ownKey else {
            throw HarnessFailure.malformed(what: "the driver's SAS", reason: "the numbers were asked for before the keys were exchanged")
        }
        let theirKey = try await take("m.key.verification.key").decode(String.self, at: "key")
        let checked = try await peer.nio.peer.send(
            "ext_ei_sas_check_commitment", ["key": .string(theirKey), "start": start, "commitment": .string(commitment)])
        guard try checked.decode(Bool.self, at: "accepted") else {
            throw HarnessFailure.malformed(what: "the other side's SAS key", reason: "it does not match its commitment")
        }
        _ = try await peer.nio.peer.send("ext_ei_sas_establish", ["txn": .string(txn), "key": .string(theirKey)])
        let codes = try await peer.nio.peer.send(
            "ext_ei_sas_codes",
            [
                "txn": .string(txn), "starter": .array([.string(peer.user.rawValue), .string(peer.device.rawValue), .string(ownKey)]),
                "accepter": .array([.string(user.rawValue), .string(device.rawValue), .string(theirKey)]),
            ])
        return try SecurityDecoding.decoded("the driver's SAS numbers") { () throws(JSONDecodingError) in
            try codes.decode([Int64].self, at: "decimals").map(Int.init)
        }
    }

    /// Sends the peer's `m.key.verification.mac` over `keys` (key ID and the key's unpadded Base64 value, as the spec
    /// MACs them).
    func sendMac(_ keys: [(id: String, value: String)]) async throws {
        let mac = try await peer.nio.peer.send(
            "ext_ei_sas_mac",
            [
                "txn": .string(txn), "sender": .array([.string(peer.user.rawValue), .string(peer.device.rawValue)]),
                "receiver": .array([.string(user.rawValue), .string(device.rawValue)]),
                "keys": .array(keys.map { .array([.string($0.id), .string($0.value)]) }),
            ])
        try await send("m.key.verification.mac", try mac.member("content").value())
    }

    /// Reads the other side's MAC (syncing the peer once when it has not read it yet) and answers whether it MACs
    /// exactly the keys of `expected` (key ID and unpadded Base64 value) and the driver's vodozemac check accepts its
    /// key-list MAC and every key's MAC.
    func theirMacAccepted(expecting expected: [(id: String, value: String)]) async throws -> Bool {
        let mac = try await take("m.key.verification.mac")
        let named = try SecurityDecoding.decoded("the other side's MAC") { () throws(JSONDecodingError) in
            try mac.member("mac").members().map(\.key.rawValue).sorted()
        }
        guard named == expected.map(\.id).sorted() else {
            return false
        }
        let checked = try await peer.nio.peer.send(
            "ext_ei_sas_check_mac",
            [
                "txn": .string(txn), "sender": .array([.string(user.rawValue), .string(device.rawValue)]),
                "receiver": .array([.string(peer.user.rawValue), .string(peer.device.rawValue)]), "mac": try mac.value(),
                "expected": .object(JSONObject(members: expected.map { JSONObject.Member(key: JSONKey($0.id), value: .string($0.value)) })),
            ])
        return try SecurityDecoding.decoded("the driver's MAC check") { () throws(JSONDecodingError) in try checked.decode(Bool.self, at: "accepted") }
    }

    /// The content of the other side's event of `type` in the flow, read by syncing the peer once when it has not read
    /// it yet; throws when it did not come.
    private func take(_ type: String) async throws -> JSONView {
        if !unread.contains(where: { $0.type == type }) {
            try await read()
        }
        guard let index = unread.firstIndex(where: { $0.type == type }) else {
            throw HarnessFailure.malformed(what: "the other side's \(type)", reason: "it did not reach the peer of flow \(txn)")
        }
        return unread.remove(at: index).content
    }

    /// Syncs the peer once without waiting and keeps the flow's events the other side sent.
    private func read() async throws {
        let drained = try await peer.nio.peer.send("ext_ei_verify_drain")
        let events = try SecurityDecoding.decoded("the driver's captured events") { () throws(JSONDecodingError) in
            try drained.member("events").elements().map { event throws(JSONDecodingError) in
                CapturedToDevice(type: try event.decode(String.self, at: "type"), sender: try event.decode(UserId.self, at: "sender"), content: try event.member("content"))
            }
        }
        unread += events.filter { event in
            event.sender == user && (try? event.content.decode(String.self, at: "transaction_id")) == txn
        }
    }

    /// Sends one event of the flow to the other side's device, in the clear.
    private func send(_ type: String, _ content: JSONValue) async throws {
        _ = try await peer.nio.peer.send(
            "ext_ei_verify_send", ["type": .string(type), "user": .string(user.rawValue), "device": .string(device.rawValue), "content": content])
    }
}

/// One to-device event the EI driver captured.
struct CapturedToDevice: Sendable {
    /// Its type.
    let type: String
    /// Its sender.
    let sender: UserId
    /// Its content.
    let content: JSONView
}

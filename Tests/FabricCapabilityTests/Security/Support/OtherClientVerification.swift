import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// Another client of the account, verifying this Mac by request and SAS as the spec has a client do it (the key
/// verification framework, `m.sas.v1`, `hkdf-hmac-sha256.v2`): a security peer's EI driver speaks every message itself
/// over real to-device messages (`Tests/Peers/EI/ext_ei_verify.py`), computes the SAS and the MACs with vodozemac, and
/// answers the Mac's secret requests with the cross-signing keys it holds, never the backup key, as the owner's Element
/// did on 13 November. Nothing here comes from Element or shares code with Fabric.
///
/// Each read syncs the peer once without waiting; a test reads inside `settle(untilAsync:)`, so the read is repeated as
/// the app commits until the message is there.
@MainActor
final class OtherClientVerification {
    /// The peer playing the other client.
    let peer: SecurityPeer
    /// The Mac's device.
    let mac: DeviceId
    /// The flow's transaction, once known.
    private(set) var txn = ""
    /// The to-device events the peer read from the Mac and no step used yet, in arrival order.
    private var unread: [CapturedToDevice] = []
    /// Every type the peer read from the Mac in this flow, in arrival order.
    private(set) var arrivals: [String] = []
    /// Every to-device event this helper's reads drained from the peer, of any flow (the peer's events are drained once,
    /// by whichever helper reads first).
    private(set) var drained: [CapturedToDevice] = []
    /// The start whose SAS the two sides run, as its sender sent it.
    private var start: JSONValue?
    /// Who sent that start.
    private(set) var starter: Side = .mac
    /// The peer's ephemeral key.
    private var ownKey = ""
    /// The Mac's ephemeral key.
    private var macKey = ""
    /// The Mac's accept, when the peer started.
    private var accept: JSONView?

    /// Which side sent something.
    enum Side: Sendable {
        /// This Mac.
        case mac
        /// The other client.
        case peer
    }

    /// The other client `peer` of the user of `mac`.
    init(peer: SecurityPeer, mac: DeviceId) {
        self.peer = peer
        self.mac = mac
    }

    /// Syncs once and keeps the Mac's to-device events; the requests of the Mac answer how many there were in all.
    func read() async throws {
        let answer = try await peer.nio.peer.send("ext_ei_verify_drain")
        let events = try SecurityDecoding.decoded("the driver's captured events") { () throws(JSONDecodingError) in
            try answer.member("events").elements().map { event throws(JSONDecodingError) in
                CapturedToDevice(type: try event.decode(String.self, at: "type"), sender: try event.decode(UserId.self, at: "sender"), content: try event.member("content"))
            }
        }
        drained += events
        for event in events where event.sender == peer.user {
            let from = (try? event.content.decode(String.self, at: "from_device")) ?? (try? event.content.decode(String.self, at: "requesting_device_id"))
            guard from == mac.rawValue || (try? event.content.decode(String.self, at: "transaction_id")) == txn else {
                continue
            }
            unread.append(event)
            arrivals.append(event.type)
        }
    }

    /// The unread events of `type` (of this flow once its transaction is known).
    func pending(_ type: String) -> [CapturedToDevice] {
        unread.filter { matches($0, type) }
    }

    /// Takes the first unread event of `type`, or nil.
    func take(_ type: String) -> JSONView? {
        guard let index = unread.firstIndex(where: { matches($0, type) }) else {
            return nil
        }
        return unread.remove(at: index).content
    }

    /// Whether `event` is of `type` and of this flow (any secret request of the Mac's counts).
    private func matches(_ event: CapturedToDevice, _ type: String) -> Bool {
        event.type == type
            && (txn.isEmpty || type == "m.secret.request" || (try? event.content.decode(String.self, at: "transaction_id")) == txn)
    }

    /// The Mac's requests the peer read so far.
    var requests: Int {
        arrivals.filter { $0 == "m.key.verification.request" }.count
    }

    /// How many of `events` are the Mac's `type` messages of the flow `txn`.
    static func count(_ type: String, of txn: String, in events: [CapturedToDevice]) -> Int {
        events.filter { $0.type == type && (try? $0.content.decode(String.self, at: "transaction_id")) == txn }.count
    }

    /// Adopts the Mac's request: its transaction is the flow's.
    func adopt(_ request: JSONView) throws {
        txn = try request.decode(String.self, at: "transaction_id")
    }

    /// The peer asks the Mac itself: an `m.key.verification.request` to the Mac's device, with a fresh transaction,
    /// stamped `milliseconds` (the server's time, standing for the other client's clock).
    func request(methods: [String], at milliseconds: Int64) async throws {
        txn = "other-\(UUID().uuidString)"
        let timestamp = try JSONDocument.parse(Array("\(milliseconds)".utf8)).root.value()
        let content: JSONValue = [
            "from_device": .string(peer.device.rawValue), "methods": .array(methods.map { .string($0) }), "transaction_id": .string(txn),
            "timestamp": timestamp,
        ]
        try await send("m.key.verification.request", content)
    }

    /// The server's time in milliseconds, from the `Date` header of its answer to `account` (whole seconds).
    static func serverMilliseconds(_ server: CapabilityServer, as account: TestAccount) async throws -> Int64 {
        let path = "/_matrix/client/versions"
        let answer = try await server.tenant.request(RawAdminRequest(method: .get, path: path), as: account)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let text = answer.headers["date"], let date = formatter.date(from: text) else {
            throw HarnessFailure.malformed(what: "the server's Date header", reason: answer.headers["date"] ?? "missing")
        }
        return Int64(date.timeIntervalSince1970 * 1000)
    }

    /// The peer answers the Mac's request: `m.key.verification.ready` offering `methods`.
    func ready(methods: [String]) async throws {
        try await send("m.key.verification.ready", ["from_device": .string(peer.device.rawValue), "methods": .array(methods.map { .string($0) })])
    }

    /// The peer starts SAS itself.
    func startSas() async throws {
        let content: JSONValue = [
            "from_device": .string(peer.device.rawValue), "method": "m.sas.v1", "key_agreement_protocols": ["curve25519-hkdf-sha256"],
            "hashes": ["sha256"], "message_authentication_codes": ["hkdf-hmac-sha256.v2"], "short_authentication_string": ["decimal", "emoji"],
            "transaction_id": .string(txn),
        ]
        start = content
        starter = .peer
        ownKey = try await createKey()
        try await send("m.key.verification.start", content)
    }

    /// The peer accepts the Mac's start `macStart`, committing to its own key over it.
    func acceptStart(_ macStart: JSONView) async throws {
        _ = try await peer.nio.peer.send("ext_ei_nio_forget", ["txn": .string(txn)])
        start = try macStart.value()
        starter = .mac
        ownKey = try await createKey()
        let made = try await peer.nio.peer.send("ext_ei_sas_commitment", ["txn": .string(txn), "start": try macStart.value()])
        let commitment = try SecurityDecoding.decoded("the commitment") { () throws(JSONDecodingError) in try made.decode(String.self, at: "commitment") }
        try await send(
            "m.key.verification.accept",
            [
                "method": "m.sas.v1", "key_agreement_protocol": "curve25519-hkdf-sha256", "hash": "sha256",
                "message_authentication_code": "hkdf-hmac-sha256.v2", "short_authentication_string": ["decimal", "emoji"],
                "commitment": .string(commitment),
            ])
    }

    /// Keeps the Mac's accept of the peer's start.
    func keepAccept(_ view: JSONView) {
        accept = view
    }

    /// Sends the peer's key (after the Mac's accept when the peer started; after the Mac's key when the Mac started).
    func sendKey() async throws {
        try await send("m.key.verification.key", ["key": .string(ownKey)])
    }

    /// Keeps the Mac's key, checks it against the Mac's commitment when the peer started, establishes the shared secret
    /// and answers the three numbers the peer shows.
    func takeMacKey(_ view: JSONView) async throws -> [Int] {
        macKey = try view.decode(String.self, at: "key")
        if case .peer = starter, let accept, let start {
            let checked = try await peer.nio.peer.send(
                "ext_ei_sas_check_commitment",
                ["key": .string(macKey), "start": start, "commitment": .string(try accept.decode(String.self, at: "commitment"))])
            guard try checked.decode(Bool.self, at: "accepted") else {
                throw HarnessFailure.malformed(what: "the Mac's SAS key", reason: "it does not match the Mac's commitment")
            }
        }
        _ = try await peer.nio.peer.send("ext_ei_sas_establish", ["txn": .string(txn), "key": .string(macKey)])
        let user = JSONValue.string(peer.user.rawValue)
        let macSide: JSONValue = .array([user, .string(mac.rawValue), .string(macKey)])
        let peerSide: JSONValue = .array([user, .string(peer.device.rawValue), .string(ownKey)])
        let codes = try await peer.nio.peer.send(
            "ext_ei_sas_codes", ["txn": .string(txn), "starter": starter == .mac ? macSide : peerSide, "accepter": starter == .mac ? peerSide : macSide])
        return try SecurityDecoding.decoded("the peer's numbers") { () throws(JSONDecodingError) in try codes.decode([Int64].self, at: "decimals").map(Int.init) }
    }

    /// The peer's MAC over its device key and the user's master key.
    func sendMac(deviceKey: String, master: String) async throws {
        let user = JSONValue.string(peer.user.rawValue)
        let made = try await peer.nio.peer.send(
            "ext_ei_sas_mac",
            [
                "txn": .string(txn), "sender": .array([user, .string(peer.device.rawValue)]), "receiver": .array([user, .string(mac.rawValue)]),
                "keys": [[.string("ed25519:\(peer.device.rawValue)"), .string(deviceKey)], [.string("ed25519:\(master)"), .string(master)]],
            ])
        var content = try SecurityDecoding.decoded("the peer's MAC") { () throws(JSONDecodingError) in try made.member("content").value() }
        if case .object(var object) = content {
            object["transaction_id"] = .string(txn)
            content = .object(object)
        }
        try await send("m.key.verification.mac", content)
    }

    /// Whether vodozemac accepts the Mac's MAC over its device key (`macDeviceKey`) and every other key it names.
    func accepts(_ macMac: JSONView, macDeviceKey: String, master: String) async throws -> Bool {
        let named = try macMac.member("mac").members().map(\.key.rawValue)
        var expected: [JSONObject.Member] = [JSONObject.Member(key: JSONKey("ed25519:\(mac.rawValue)"), value: .string(macDeviceKey))]
        if named.contains("ed25519:\(master)") {
            expected.append(JSONObject.Member(key: JSONKey("ed25519:\(master)"), value: .string(master)))
        }
        let user = JSONValue.string(peer.user.rawValue)
        let checked = try await peer.nio.peer.send(
            "ext_ei_sas_check_mac",
            [
                "txn": .string(txn), "sender": .array([user, .string(mac.rawValue)]), "receiver": .array([user, .string(peer.device.rawValue)]),
                "mac": try macMac.value(), "expected": .object(JSONObject(members: expected)),
            ])
        return try checked.decode(Bool.self, at: "accepted")
    }

    /// The peer's `m.key.verification.done`.
    func done() async throws {
        try await send("m.key.verification.done", [:])
    }

    /// Answers the Mac's cross-signing secret requests over Olm with the keys the peer holds; never the backup key.
    /// Returns the names the Mac asked for.
    func answerCrossSigningRequests() async throws -> [String] {
        var names: [String] = []
        while let request = take("m.secret.request") {
            guard (try? request.decode(String.self, at: "action")) == "request", let name = try? request.decode(String.self, at: "name") else {
                continue
            }
            names.append(name)
            guard name.hasPrefix("m.cross_signing.") else {
                continue
            }
            _ = try await peer.nio.peer.send(
                "ext_ei_secret_send",
                [
                    "request_id": .string(try request.decode(String.self, at: "request_id")), "name": .string(name), "user": .string(peer.user.rawValue),
                    "device": .string(mac.rawValue),
                ])
        }
        return names
    }

    /// A new SAS for the flow; the peer's ephemeral key.
    private func createKey() async throws -> String {
        let created = try await peer.nio.peer.send("ext_ei_sas_create", ["txn": .string(txn)])
        return try SecurityDecoding.decoded("the peer's SAS key") { () throws(JSONDecodingError) in try created.decode(String.self, at: "key") }
    }

    /// One plaintext event of the flow to the Mac.
    private func send(_ type: String, _ content: JSONValue) async throws {
        var body = content
        if case .object(var object) = body {
            object["transaction_id"] = .string(txn)
            body = .object(object)
        }
        _ = try await peer.nio.peer.send(
            "ext_ei_verify_send",
            ["type": .string(type), "user": .string(peer.user.rawValue), "device": .string(mac.rawValue), "content": body])
    }
}

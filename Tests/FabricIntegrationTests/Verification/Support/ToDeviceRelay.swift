import FabricAPI
import FabricCore
import FabricJSON
import FabricTestServer
import FabricTestTime
import Foundation
import Synchronization

/// An in-memory homeserver for the to-device traffic and keys of one Fabric device under test, answering in the test
/// process as the device's `RequestSender` (docs/TESTING.md 2, "Servers"; ES 1.13): Fabric's `/sendToDevice` requests
/// land in an outbox the test reads, the events the test delivers come back in the `to_device` section of Fabric's next
/// `/sync`, and `/keys/query`, `/keys/claim` and `/keys/signatures/upload` are answered from a key directory the test
/// publishes into (`KeysResponse` objects, the driver devices' keys) and Fabric's own uploads fill. Every answer is
/// given at once, carries the homeserver's `Date` (the relay's start moved by the manual clock), and is recorded in the
/// request log, so absence is an exact count and nothing waits on real or simulated time.
///
/// What the relay knows of the protocol is the server side of the client-server API's key and to-device endpoints, read
/// by member name; a request it does not serve is answered 404 `M_UNRECOGNIZED` and logged, so a test sees it.
///
/// ```swift
/// let relay = ToDeviceRelay(time: time, start: start, own: own)
/// relay.deliver("m.key.verification.request", from: driverUser, content: request)
/// try await device.sync()                       // the request arrives in the to-device section
/// let ready = relay.outbox(type: "m.key.verification.ready")
/// ```
final class ToDeviceRelay: RequestSender {
    /// The client API's path prefix.
    static let client = "/_matrix/client/v3/"

    /// The clocks that date every answer and stamp its receipt.
    private let time: ManualTimeSource
    /// The homeserver's time when `time` read zero.
    private let start: ServerInstant
    /// The account the device under test belongs to: only its own user's `user_signing` key is listed to it.
    private let account: UserId
    /// Everything the relay holds.
    private let state = Mutex(RelayState())

    /// A relay for a device of `account` whose homeserver reads `start` while `time` reads zero.
    init(time: ManualTimeSource, start: ServerInstant, account: UserId) {
        self.time = time
        self.start = start
        self.account = account
    }

    /// The homeserver's time now.
    var now: ServerInstant {
        start.advanced(by: time.continuous.now.offset)
    }

    // MARK: The test's side

    /// Queues a to-device event of `type` sent by `user` for Fabric's next `/sync` (the sending device is named in the
    /// content, as the spec's to-device envelope carries only the user).
    func deliver(_ type: String, from user: UserId, content: JSONValue) {
        let event: JSONValue = ["type": .string(type), "sender": .string(user.rawValue), "content": content]
        state.withLock { $0.inbound.append(event) }
    }

    /// Names `user` in `device_lists.changed` of Fabric's next `/sync`.
    func markChanged(_ user: UserId) {
        state.withLock { $0.changed.append(user.rawValue) }
    }

    /// Publishes the device object `object` of `device` of `user`, replacing an earlier one.
    func publish(device: DeviceId, of user: UserId, object: JSONValue) {
        state.withLock { $0.devices[user.rawValue, default: [:]][device.rawValue] = object }
    }

    /// Publishes `identity`'s cross-signing keys, replacing the user's earlier ones.
    func publish(_ identity: TestIdentity) throws {
        let keys = PublishedIdentity(
            master: try identity.object("master", identity.master), selfSigning: try identity.object("self_signing", identity.selfSigning),
            userSigning: try identity.object("user_signing", identity.userSigning))
        state.withLock { $0.identities[identity.user.rawValue] = keys }
    }

    /// Makes `key` (a signed `signed_curve25519` object with its key ID) the next one-time key `/keys/claim` hands out
    /// for `device` of `user`.
    func offerOneTimeKey(_ key: ClaimableKey, of user: UserId, device: DeviceId) {
        state.withLock { $0.oneTimeKeys[user.rawValue, default: [:]][device.rawValue, default: []].append(key) }
    }

    /// Claims the next one-time key of `device` of `user` as another client would: Fabric's own come from its uploads.
    func claimOneTimeKey(of user: UserId, device: DeviceId) -> ClaimableKey? {
        state.withLock { $0.claim(user: user.rawValue, device: device.rawValue) }
    }

    /// Answers the next signature uploads as `answers` say, in order; once they are spent every upload is accepted.
    func answerSignatureUploads(_ answers: [SignatureAnswer]) {
        state.withLock { $0.signatureAnswers.append(contentsOf: answers) }
    }

    /// Answers the next `count` `/keys/claim` requests 503 `M_UNKNOWN`, so a claim waits on its backoff (a server
    /// that cannot reach the other device's keys for a while).
    func failClaims(_ count: Int) {
        state.withLock { $0.claimFailures += count }
    }

    /// Answers the next `count` `PUT /sendToDevice` requests 502 without delivering them (a gateway that lost its
    /// upstream), so a frozen request waits on its backoff.
    func failToDevice(_ count: Int) {
        state.withLock { $0.toDeviceFailures += count }
    }

    /// Removes `device` of `user` from what `/keys/query` lists (the device signed out).
    func unpublish(device: DeviceId, of user: UserId) {
        state.withLock { _ = $0.devices[user.rawValue]?.removeValue(forKey: device.rawValue) }
    }

    /// Every to-device message Fabric sent, in order.
    var outbox: [RelayedMessage] {
        state.withLock { $0.outbox }
    }

    /// The messages of `type` Fabric sent, in order.
    func outbox(type: String) -> [RelayedMessage] {
        outbox.filter { $0.type == type }
    }

    /// Every request Fabric made, in order.
    var requests: [RelayRequest] {
        state.withLock { $0.log }
    }

    /// The requests Fabric made to the client API path `path` (`keys/signatures/upload`), in order.
    func requests(to path: String) -> [RelayRequest] {
        requests.filter { $0.path == Self.client + path }
    }

    /// The device object `/keys/query` lists now for `device` of `user`.
    func publishedDevice(_ device: DeviceId, of user: UserId) -> JSONValue? {
        state.withLock { $0.devices[user.rawValue]?[device.rawValue] }
    }

    /// The signing key IDs the device object of `device` of `user` holds signatures of, sorted.
    func signatures(of device: DeviceId, of user: UserId) -> [String] {
        let object = publishedDevice(device, of: user)
        return (object?.field("signatures")?.field(user.rawValue)?.objectMembers ?? []).map(\.key.rawValue).sorted()
    }

    // MARK: RequestSender

    /// Serves `endpoint`'s request at once and decodes the answer as the coordinator would.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        let request = ServerRequest(endpoint, scope: scope)
        let body: JSONValue? =
            switch request.body.json {
            case .parsed(let document): try? document.root.value()
            case .notJSON: nil
            }
        let date = now
        let served = state.withLock { state in
            state.log.append(RelayRequest(method: request.method, path: request.path, body: body))
            return state.serve(request, body: body ?? .object(JSONObject()), account: account)
        }
        let answer: ServerResponse
        switch served {
        case .answer(let response):
            answer = response
        case .answerLost:
            throw ServerAnswerClassification.failure(.connectionLost, effect: E.effect)
        }
        let bytes: [UInt8] =
            switch answer.body {
            case .json(let json): json.encoded()
            case .bytes(let raw, _): raw
            }
        guard (200..<300).contains(answer.status) else {
            throw ServerAnswerClassification.failure(status: answer.status, body: bytes)
        }
        let value: E.Response
        do throws(ResponseDecodingError) {
            value = try E.decode(HTTPResponse(status: answer.status, body: .memory(bytes)))
        } catch {
            throw .protocolViolation(error)
        }
        return Received(value: value, receivedAt: time.timeSource.continuousNow, serverDate: .known(date), trace: RequestTrace(id: options.trace, attempt: 1))
    }

    /// The same path as `send`: the relay has no single flight, negative cache or retry of its own.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await send(endpoint, scope: scope, options: options.base)
    }
}

/// How the relay answers one signature upload.
enum SignatureAnswer: Sendable {
    /// It stores the signatures and answers with no failures.
    case accept
    /// It stores the signatures and the connection drops before the answer comes back (an upload with an unknown
    /// outcome).
    case acceptAndLoseTheAnswer
    /// It stores nothing and answers with these `failures`.
    case refuse(JSONValue)
}

/// A one-time key `/keys/claim` hands out.
struct ClaimableKey: Sendable, Equatable {
    /// Its key ID, `signed_curve25519:<id>`.
    let id: String
    /// The signed key object.
    let object: JSONValue
}

/// One to-device message Fabric sent.
struct RelayedMessage: Sendable, Equatable {
    /// The event type.
    let type: String
    /// The recipient user.
    let user: String
    /// The recipient device, `*` for every device.
    let device: String
    /// The content.
    let content: JSONValue

    /// The content's `transaction_id`.
    var transaction: String? {
        content.field("transaction_id")?.textValue
    }
}

/// One request Fabric made.
struct RelayRequest: Sendable, Equatable {
    /// The method.
    let method: HTTPMethod
    /// The path.
    let path: String
    /// The JSON body, absent when there was none.
    let body: JSONValue?
}

/// A user's published cross-signing keys.
private struct PublishedIdentity: Sendable {
    /// The master key object.
    var master: JSONValue
    /// The self-signing key object.
    var selfSigning: JSONValue
    /// The user-signing key object.
    var userSigning: JSONValue
}

/// What serving one request came to.
private enum Served: Sendable {
    /// An answer.
    case answer(ServerResponse)
    /// The answer is lost on the way back.
    case answerLost
}

/// The relay's state.
private struct RelayState: Sendable {
    /// Every request, in order.
    var log: [RelayRequest] = []
    /// Fabric's to-device messages, in order.
    var outbox: [RelayedMessage] = []
    /// Events for Fabric's next `/sync`.
    var inbound: [JSONValue] = []
    /// Users for `device_lists.changed` of Fabric's next `/sync`.
    var changed: [String] = []
    /// `/sync` answers given.
    var syncs = 0
    /// Device objects by user and device.
    var devices: [String: [String: JSONValue]] = [:]
    /// Cross-signing keys by user.
    var identities: [String: PublishedIdentity] = [:]
    /// Claimable one-time keys by user and device, oldest first.
    var oneTimeKeys: [String: [String: [ClaimableKey]]] = [:]
    /// How the next signature uploads are answered.
    var signatureAnswers: [SignatureAnswer] = []
    /// Claims still to be answered 503.
    var claimFailures = 0
    /// To-device requests still to be answered 502.
    var toDeviceFailures = 0

    /// Serves one request of a device of `account`.
    mutating func serve(_ request: ServerRequest, body: JSONValue, account: UserId) -> Served {
        let path = request.path
        let client = ToDeviceRelay.client
        switch (request.method, path) {
        case (.get, client + "sync"):
            return .answer(.ok(sync()))
        case (.post, client + "keys/query"):
            return .answer(.ok(query(body, account: account)))
        case (.post, client + "keys/upload"):
            return .answer(.ok(upload(body, account: account)))
        case (.post, client + "keys/claim"):
            guard claimFailures == 0 else {
                claimFailures -= 1
                return .answer(.matrixError(status: 503, errcode: "M_UNKNOWN", message: "the relay holds this claim"))
            }
            return .answer(.ok(claim(body)))
        case (.post, client + "keys/signatures/upload"):
            return signatures(body)
        case (.put, _) where path.hasPrefix(client + "sendToDevice/") && toDeviceFailures > 0:
            toDeviceFailures -= 1
            return .answer(.matrixError(status: 502, errcode: "M_UNKNOWN", message: "the relay holds this send"))
        case (.put, _) where path.hasPrefix(client + "sendToDevice/"):
            let segments = path.dropFirst((client + "sendToDevice/").count).split(separator: "/").map { String($0).removingPercentEncoding ?? String($0) }
            guard segments.count == 2 else {
                return .answer(.matrixError(status: 404, errcode: "M_UNRECOGNIZED", message: "no such path"))
            }
            sendToDevice(type: segments[0], body: body)
            return .answer(.ok(.object(JSONObject())))
        default:
            return .answer(.matrixError(status: 404, errcode: "M_UNRECOGNIZED", message: "the relay does not serve \(path)"))
        }
    }

    /// The next `/sync` answer: the queued events and changed users, then nothing until more come.
    private mutating func sync() -> JSONValue {
        syncs += 1
        let events = inbound
        let users = changed
        inbound = []
        changed = []
        return [
            "next_batch": .string("relay-\(syncs)"), "to_device": ["events": .array(events)],
            "device_lists": ["changed": .array(users.map { .string($0) }), "left": []],
        ]
    }

    /// The `/keys/query` answer for the users the body names (every device of each).
    private func query(_ body: JSONValue, account: UserId) -> JSONValue {
        var deviceKeys = JSONObject()
        var masters = JSONObject()
        var selfSigning = JSONObject()
        var userSigning = JSONObject()
        for member in body.field("device_keys")?.objectMembers ?? [] {
            let user = member.key.rawValue
            let wanted = (member.value.arrayElements ?? []).compactMap(\.textValue)
            let listed = (devices[user] ?? [:]).filter { wanted.isEmpty || wanted.contains($0.key) }
            deviceKeys[member.key] = .object(JSONObject(members: listed.keys.sorted().compactMap { id in listed[id].map { JSONObject.Member(key: JSONKey(id), value: $0) } }))
            guard let identity = identities[user] else {
                continue
            }
            masters[member.key] = identity.master
            selfSigning[member.key] = identity.selfSigning
            if user == account.rawValue {
                userSigning[member.key] = identity.userSigning
            }
        }
        return [
            "device_keys": .object(deviceKeys), "master_keys": .object(masters), "self_signing_keys": .object(selfSigning),
            "user_signing_keys": .object(userSigning), "failures": [:],
        ]
    }

    /// Stores the device keys and one-time keys of an upload by the device of `account` and answers the count left.
    private mutating func upload(_ body: JSONValue, account: UserId) -> JSONValue {
        if let keys = body.field("device_keys"), let device = keys.field("device_id")?.textValue {
            devices[account.rawValue, default: [:]][device] = keys
        }
        let device = body.field("device_keys")?.field("device_id")?.textValue ?? devices[account.rawValue]?.keys.sorted().first
        if let device {
            for key in body.field("one_time_keys")?.objectMembers ?? [] {
                oneTimeKeys[account.rawValue, default: [:]][device, default: []].append(ClaimableKey(id: key.key.rawValue, object: key.value))
            }
        }
        let left = device.map { oneTimeKeys[account.rawValue]?[$0]?.count ?? 0 } ?? 0
        return ["one_time_key_counts": ["signed_curve25519": .int(left)]]
    }

    /// The `/keys/claim` answer: the next one-time key of each named device that has one.
    private mutating func claim(_ body: JSONValue) -> JSONValue {
        var claimed = JSONObject()
        for user in body.field("one_time_keys")?.objectMembers ?? [] {
            var byDevice = JSONObject()
            for device in user.value.objectMembers ?? [] {
                guard let key = claim(user: user.key.rawValue, device: device.key.rawValue) else {
                    continue
                }
                byDevice[device.key] = .object(JSONObject(members: [JSONObject.Member(key: JSONKey(key.id), value: key.object)]))
            }
            claimed[user.key] = .object(byDevice)
        }
        return ["one_time_keys": .object(claimed), "failures": [:]]
    }

    /// Takes the next one-time key of `device` of `user`.
    mutating func claim(user: String, device: String) -> ClaimableKey? {
        guard var keys = oneTimeKeys[user]?[device], !keys.isEmpty else {
            return nil
        }
        let key = keys.removeFirst()
        oneTimeKeys[user]?[device] = keys
        return key
    }

    /// Serves a signature upload as the next scripted answer says.
    private mutating func signatures(_ body: JSONValue) -> Served {
        let answer = signatureAnswers.isEmpty ? SignatureAnswer.accept : signatureAnswers.removeFirst()
        switch answer {
        case .accept:
            merge(body)
            return .answer(.ok(["failures": [:]]))
        case .acceptAndLoseTheAnswer:
            merge(body)
            return .answerLost
        case .refuse(let failures):
            return .answer(.ok(["failures": failures]))
        }
    }

    /// Adds the uploaded signatures to the stored device objects and master keys they name.
    private mutating func merge(_ body: JSONValue) {
        for user in body.objectMembers ?? [] {
            for entry in user.value.objectMembers ?? [] {
                let uploaded = entry.value.field("signatures")?.objectMembers ?? []
                if let stored = devices[user.key.rawValue]?[entry.key.rawValue] {
                    devices[user.key.rawValue]?[entry.key.rawValue] = Self.adding(uploaded, to: stored)
                } else if let identity = identities[user.key.rawValue],
                    (identity.master.field("keys")?.objectMembers ?? []).contains(where: { $0.value.textValue == entry.key.rawValue })
                {
                    identities[user.key.rawValue]?.master = Self.adding(uploaded, to: identity.master)
                }
            }
        }
    }

    /// `object` with the signatures of `uploaded` (by signer, then key ID) added to its own.
    private static func adding(_ uploaded: [JSONObject.Member], to object: JSONValue) -> JSONValue {
        var signatures: JSONObject =
            switch object.field("signatures") {
            case .object(let existing)?: existing
            default: JSONObject()
            }
        for signer in uploaded {
            var bySigner: JSONObject =
                switch signatures[signer.key] {
                case .object(let existing)?: existing
                default: JSONObject()
                }
            for signature in signer.value.objectMembers ?? [] {
                bySigner[signature.key] = signature.value
            }
            signatures[signer.key] = .object(bySigner)
        }
        return object.setting("signatures", to: .object(signatures))
    }

    /// Records each message of a to-device send.
    private mutating func sendToDevice(type: String, body: JSONValue) {
        for user in body.field("messages")?.objectMembers ?? [] {
            for device in user.value.objectMembers ?? [] {
                outbox.append(RelayedMessage(type: type, user: user.key.rawValue, device: device.key.rawValue, content: device.value))
            }
        }
    }
}

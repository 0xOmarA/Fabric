import FabricAPI
import FabricCore
import FabricJSON
import FabricTestServer
import FabricTestTime
import Synchronization

/// The key routes of a homeserver for the silent cross-signing bootstrap (EI 1.12, 1.28; spec "Cross-signing", "Key
/// management API"): a `MemoryHomeserver` whose four routes answer from one model of one account.
///
/// `POST /keys/upload` stores the device keys it carries and answers the one-time keys it got; while uploads are held
/// it parks instead, as a server whose answer has not come back yet, and `releaseKeyUploads()` stores and answers the
/// parked ones, while `rejectKeyUploads()` answers them, and every later one, `400 M_INVALID_PARAM` without storing
/// anything, as a server that refuses the device's keys for good. `POST /keys/device_signing/upload` stores the
/// published cross-signing keys. `POST /keys/signatures/upload` merges a signature of a device into that device's
/// stored keys, so the next `/keys/query` lists it (as tuwunel does), and refuses the signature of a device whose keys
/// it does not hold with a `failures` entry, as a server that never saw the device's upload does; one made with
/// `refusingEverySignature` refuses every signature that way, held keys or not. `POST /keys/query` lists the stored
/// device keys and cross-signing keys. Every signature upload is recorded with whether it was refused, in arrival order.
///
/// The first `answeredSignatureLimit` signature uploads are answered and later ones park unrecorded: a client that signs
/// again and again (a refusal it keeps answering with a new signature) then reaches quiescence after a few uploads, so
/// the test fails on the recorded uploads instead of looping until the runner's watchdog.
final class DeviceSigningServer: Sendable {
    /// The homeserver the routes are added to; every other request parks there.
    let home: MemoryHomeserver
    /// The model, shared with the routes.
    private let model: DeviceSigningModelBox

    /// `POST /keys/upload`.
    static let keysUpload = RequestPattern(.post, "/_matrix/client/v3/keys/upload")
    /// Signature uploads answered before later ones park.
    static let answeredSignatureLimit = 4
    /// The answer to a key upload the server refuses.
    private static let keysRejected = ServerResponse.matrixError(status: 400, errcode: "M_INVALID_PARAM", message: "the device keys are refused")

    /// A server on `time` for `user`, holding key uploads from the start when `holdingKeyUploads`, and refusing every
    /// signature when `refusingEverySignature`.
    init(time: ManualTimeSource, user: UserId, holdingKeyUploads: Bool, refusingEverySignature: Bool = false) {
        home = MemoryHomeserver(time: time)
        let model = DeviceSigningModelBox(
            DeviceSigningModel(
                user: user.rawValue, keyUploads: holdingKeyUploads ? .holding : .storing, refusingEverySignature: refusingEverySignature))
        self.model = model
        home.addRoute(
            MemoryRoute("keys.upload", serving: Self.keysUpload) { request, _ in
                model.state.withLock { state in
                    switch state.keyUploads {
                    case .holding: .park
                    case .storing: .answer(.response(state.upload(Self.body(of: request))))
                    case .rejecting: .answer(.response(Self.keysRejected))
                    }
                }
            })
        home.addRoute(
            MemoryRoute("keys.deviceSigning", serving: RequestPattern(.post, "/_matrix/client/v3/keys/device_signing/upload")) { request, _ in
                .answer(.response(model.state.withLock { $0.publish(Self.body(of: request)) }))
            })
        home.addRoute(
            MemoryRoute("keys.signatures", serving: RequestPattern(.post, "/_matrix/client/v3/keys/signatures/upload")) { request, _ in
                model.state.withLock { state in
                    state.signatures.count < Self.answeredSignatureLimit ? .answer(.response(state.sign(Self.body(of: request)))) : .park
                }
            })
        home.addRoute(
            MemoryRoute("keys.query", serving: RequestPattern(.post, "/_matrix/client/v3/keys/query")) { _, _ in
                .answer(.response(model.state.withLock { $0.query() }))
            })
    }

    /// Stops holding key uploads: the parked ones are stored and answered now, later ones on arrival.
    func releaseKeyUploads() {
        let model = model
        home.update { context in
            for parked in context.parked(matching: Self.keysUpload) {
                let response = model.state.withLock { $0.upload(Self.body(of: parked.request)) }
                context.answer(parked.exchange, with: .response(response))
            }
            model.state.withLock { $0.keyUploads = .storing }
        }
    }

    /// Stores key uploads from now on, as a server that stopped refusing them.
    func storeKeyUploads() {
        model.state.withLock { $0.keyUploads = .storing }
    }

    /// Refuses key uploads from now on: the parked ones and every later one are answered `400 M_INVALID_PARAM`, and
    /// nothing is stored.
    func rejectKeyUploads() {
        let model = model
        home.update { context in
            for parked in context.parked(matching: Self.keysUpload) {
                context.answer(parked.exchange, with: .response(Self.keysRejected))
            }
            model.state.withLock { $0.keyUploads = .rejecting }
        }
    }

    /// Every signature upload of a device received, oldest first.
    var signatureUploads: [DeviceSignatureUpload] {
        model.state.withLock { $0.signatures }
    }

    /// The device keys the server holds for `device`, as `/keys/query` lists them.
    func deviceKeys(of device: DeviceId) -> JSONValue? {
        model.state.withLock { $0.devices[device.rawValue] }
    }

    /// The published self-signing public key (unpadded Base64), once an identity was uploaded.
    var selfSigningKey: String? {
        model.state.withLock { state in
            state.crossSigning["self_signing_key"]?.field("keys")?.objectMembers?.first?.value.textValue
        }
    }

    /// Whether a master key is published.
    var publishesMaster: Bool {
        model.state.withLock { $0.crossSigning["master_key"] != nil }
    }

    /// The JSON body of `request`, or `null` when it has none.
    private static func body(of request: ServerRequest) -> JSONValue {
        guard case .bytes(let bytes) = request.body, let parsed = try? JSONDocument.parse(bytes).root.decode(JSONValue.self) else {
            return .null
        }
        return parsed
    }
}

/// One signature upload of a device: which device and whether the server refused it.
struct DeviceSignatureUpload: Sendable, Equatable {
    /// The signed device.
    let device: String
    /// Whether the server refused it (it held no keys for the device).
    let refused: Bool
}

/// The model behind a lock, shared by the server and its routes.
private final class DeviceSigningModelBox: Sendable {
    /// The model.
    let state: Mutex<DeviceSigningModel>

    /// A box holding `model`.
    init(_ model: DeviceSigningModel) {
        state = Mutex(model)
    }
}

/// How the server answers `POST /keys/upload`.
private enum KeyUploadAnswer {
    /// It parks the upload.
    case holding
    /// It stores the keys and answers.
    case storing
    /// It refuses the keys for good.
    case rejecting
}

/// What the server knows of its one account.
private struct DeviceSigningModel {
    /// The account.
    let user: String
    /// How key uploads are answered.
    var keyUploads: KeyUploadAnswer
    /// Whether every signature is refused, held keys or not.
    let refusingEverySignature: Bool
    /// The stored device keys by device ID, with the signatures merged into them.
    var devices: [String: JSONValue] = [:]
    /// The published cross-signing keys by upload member (`master_key`, `self_signing_key`, `user_signing_key`).
    var crossSigning: [String: JSONValue] = [:]
    /// Every device signature upload, oldest first.
    var signatures: [DeviceSignatureUpload] = []

    /// Stores the device keys of `body` and answers the one-time keys it carried.
    mutating func upload(_ body: JSONValue) -> ServerResponse {
        if let keys = body.field("device_keys"), let device = keys.field("device_id")?.textValue {
            devices[device] = keys
        }
        let count = body.field("one_time_keys")?.objectMembers?.count ?? 0
        return .ok(["one_time_key_counts": ["signed_curve25519": .number(JSONNumber(Int64(count)))]])
    }

    /// Stores the cross-signing keys of `body`.
    mutating func publish(_ body: JSONValue) -> ServerResponse {
        for member in body.objectMembers ?? [] where member.key.rawValue != "auth" {
            crossSigning[member.key.rawValue] = member.value
        }
        return .ok(.object(JSONObject()))
    }

    /// Merges each signature of a device of the account into its stored keys, or refuses it when no keys are stored or
    /// every signature is refused (the bootstrap signs nothing but this device).
    mutating func sign(_ body: JSONValue) -> ServerResponse {
        var failures = JSONObject()
        for owner in body.objectMembers ?? [] where owner.key.rawValue == user {
            var refused = JSONObject()
            for signed in owner.value.objectMembers ?? [] {
                let id = signed.key.rawValue
                guard let stored = devices[id], !refusingEverySignature else {
                    signatures.append(DeviceSignatureUpload(device: id, refused: true))
                    refused[signed.key] = ["errcode": "M_INVALID_SIGNATURE", "error": "no keys are known for this device"]
                    continue
                }
                signatures.append(DeviceSignatureUpload(device: id, refused: false))
                devices[id] = Self.merging(signaturesOf: signed.value, into: stored)
            }
            if !refused.members.isEmpty {
                failures[owner.key] = .object(refused)
            }
        }
        return .ok(["failures": .object(failures)])
    }

    /// The account's stored device keys and cross-signing keys.
    func query() -> ServerResponse {
        let key = JSONKey(user)
        var listed = JSONObject()
        for (device, keys) in devices.sorted(by: { $0.key < $1.key }) {
            listed[JSONKey(device)] = keys
        }
        func published(_ member: String) -> JSONValue {
            guard let object = crossSigning[member] else {
                return .object(JSONObject())
            }
            return .object(JSONObject(members: [JSONObject.Member(key: key, value: object)]))
        }
        return .ok([
            "failures": .object(JSONObject()), "device_keys": .object(JSONObject(members: [JSONObject.Member(key: key, value: .object(listed))])),
            "master_keys": published("master_key"), "self_signing_keys": published("self_signing_key"),
            "user_signing_keys": published("user_signing_key"),
        ])
    }

    /// `stored` with the signatures of `uploaded` added to its own.
    private static func merging(signaturesOf uploaded: JSONValue, into stored: JSONValue) -> JSONValue {
        guard case .object(var object) = stored, case .object(let added)? = uploaded.field("signatures") else {
            return stored
        }
        var signatures: JSONObject
        if case .object(let existing)? = object["signatures"] {
            signatures = existing
        } else {
            signatures = JSONObject()
        }
        for signer in added.members {
            var merged: JSONObject
            if case .object(let existing)? = signatures[signer.key] {
                merged = existing
            } else {
                merged = JSONObject()
            }
            for entry in signer.value.objectMembers ?? [] {
                merged[entry.key] = entry.value
            }
            signatures[signer.key] = .object(merged)
        }
        object["signatures"] = .object(signatures)
        return .object(object)
    }
}

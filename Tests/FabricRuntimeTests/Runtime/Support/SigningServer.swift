import FabricAPI
import FabricCore
import FabricJSON
import FabricTestServer
import FabricTestTime
import Synchronization

/// The cross-signing part of a homeserver for the held-verification tests (EI 1.12, 1.24; spec "Cross-signing"): a
/// `MemoryHomeserver` whose two routes answer `POST /keys/signatures/upload` and `POST /keys/query` from one model. The
/// model holds each user's published master key object; an upload either merges its signatures into the stored object
/// (so the next `/keys/query` returns them, as tuwunel does) or, while the server refuses, answers every signature as a
/// `failures` entry `M_INVALID_SIGNATURE` and merges nothing. Every upload is recorded with its body in arrival order,
/// so a test reads exactly how many went out and which key signed each.
final class SigningServer: Sendable {
    /// The homeserver the routes are added to; every other request parks there.
    let home: MemoryHomeserver
    /// The published master key objects and the uploads, shared with the routes.
    private let model: SigningModelBox

    /// A server on `time` publishing `masters` (each user's master key object, as JSON), accepting signatures.
    init(time: ManualTimeSource, masters: [String: JSONValue]) {
        home = MemoryHomeserver(time: time)
        let model = SigningModelBox(SigningModel(masters: masters))
        self.model = model
        home.addRoute(
            MemoryRoute("signatures.upload", serving: RequestPattern(.post, "/_matrix/client/v3/keys/signatures/upload")) { request, _ in
                .answer(.response(model.state.withLock { $0.upload(Self.body(of: request)) }))
            })
        home.addRoute(
            MemoryRoute("keys.query", serving: RequestPattern(.post, "/_matrix/client/v3/keys/query")) { request, _ in
                .answer(.response(model.state.withLock { $0.query(Self.body(of: request)) }))
            })
    }

    /// Makes later uploads refused (`refusing`) or accepted.
    func setRefusing(_ refusing: Bool) {
        model.state.withLock { $0.refusing = refusing }
    }

    /// Every upload received, oldest first: the signed object of each signature it carried.
    var uploads: [UploadedSignature] {
        model.state.withLock { $0.uploads }
    }

    /// The JSON body of `request`, or `null` when it has none.
    private static func body(of request: ServerRequest) -> JSONValue {
        guard case .bytes(let bytes) = request.body, let parsed = try? JSONDocument.parse(bytes).root.decode(JSONValue.self) else {
            return .null
        }
        return parsed
    }
}

/// One signed object an upload carried: whose key it is, the key's ID and the object as uploaded.
struct UploadedSignature: Sendable, Equatable {
    /// The user the signed key belongs to.
    let user: String
    /// The key's ID in the upload (a master key's Base64 public key).
    let keyID: String
    /// The object with its signatures.
    let object: JSONValue
}

/// The signing model behind a lock, shared by the server and its routes.
private final class SigningModelBox: Sendable {
    /// The model.
    let state: Mutex<SigningModel>

    /// A box holding `model`.
    init(_ model: SigningModel) {
        state = Mutex(model)
    }
}

/// What the signing server knows.
private struct SigningModel {
    /// Each user's published master key object.
    var masters: [String: JSONValue]
    /// Whether uploads are refused.
    var refusing = false
    /// Every uploaded signature, oldest first.
    var uploads: [UploadedSignature] = []

    /// Records the upload `body` and merges or refuses its signatures.
    mutating func upload(_ body: JSONValue) -> ServerResponse {
        guard case .object(let users) = body else {
            return .matrixError(status: 400, errcode: "M_BAD_JSON", message: "not an object")
        }
        var failures = JSONObject()
        for user in users.members {
            guard case .object(let keys) = user.value else {
                continue
            }
            var refused = JSONObject()
            for key in keys.members {
                uploads.append(UploadedSignature(user: user.key.rawValue, keyID: key.key.rawValue, object: key.value))
                if refusing {
                    refused[key.key] = ["errcode": "M_INVALID_SIGNATURE", "error": "refused by the test"]
                } else {
                    masters[user.key.rawValue] = Self.merging(signaturesOf: key.value, into: masters[user.key.rawValue])
                }
            }
            if !refused.members.isEmpty {
                failures[user.key] = .object(refused)
            }
        }
        return .ok(["failures": .object(failures)])
    }

    /// Answers a `/keys/query` of `body`'s users: no devices, and each user's master key object when one is published.
    func query(_ body: JSONValue) -> ServerResponse {
        guard case .object(let fields) = body, case .object(let wanted)? = fields["device_keys"] else {
            return .matrixError(status: 400, errcode: "M_BAD_JSON", message: "no device_keys")
        }
        var devices = JSONObject()
        var listed = JSONObject()
        for user in wanted.keys {
            devices[user] = .object(JSONObject())
            if let master = masters[user.rawValue] {
                listed[user] = master
            }
        }
        return .ok([
            "failures": .object(JSONObject()), "device_keys": .object(devices), "master_keys": .object(listed),
            "self_signing_keys": .object(JSONObject()), "user_signing_keys": .object(JSONObject()),
        ])
    }

    /// `stored` with the signatures of `uploaded` added to its own.
    private static func merging(signaturesOf uploaded: JSONValue, into stored: JSONValue?) -> JSONValue {
        guard case .object(var object)? = stored, case .object(let carried) = uploaded, case .object(let added)? = carried["signatures"] else {
            return stored ?? uploaded
        }
        var signatures: JSONObject
        if case .object(let existing)? = object["signatures"] {
            signatures = existing
        } else {
            signatures = JSONObject()
        }
        for signer in added.members {
            guard case .object(let entries) = signer.value else {
                continue
            }
            var merged: JSONObject
            if case .object(let existing)? = signatures[signer.key] {
                merged = existing
            } else {
                merged = JSONObject()
            }
            for entry in entries.members {
                merged[entry.key] = entry.value
            }
            signatures[signer.key] = .object(merged)
        }
        object["signatures"] = .object(signatures)
        return .object(object)
    }
}

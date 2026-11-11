import FabricAPI
import FabricCore
import FabricCrypto
import FabricJSON
import FabricTestServer
import FabricTestTime
import Foundation
import Synchronization

/// The key server of one account for the in-process identity-reset crash matrix (EI 1.28, 4.3; docs/TESTING.md rule 5,
/// "Servers"): a `MemoryHomeserver` whose routes answer, from one model of one user, every request the identity
/// operations, the key upload and the own device-list query send, with tuwunel's rules for each (the two tuwunel cases of
/// `IdentityOperationTests` run the same reset against tuwunel and `checker.py`, so the rules here are judged on a real
/// server too).
///
/// - `POST /keys/upload` stores the device keys it carries and counts the one-time keys of the device.
/// - `POST /keys/query` lists the stored device keys and the published cross-signing keys.
/// - `POST /keys/device_signing/upload` follows MSC3967 as tuwunel does (EI T4): with no master published the keys are
///   stored without authentication; the published keys again are a no-op; any other keys need the password stage, a
///   `401` with a new session and the `m.login.password` flow when the body has no `auth`, and a `401` `M_FORBIDDEN` for
///   a wrong password or a session the server never opened.
/// - `POST /keys/signatures/upload` merges a signature by the published self-signing key into the stored keys of a
///   device of the user when it verifies over the device keys' canonical bytes; a device it holds no keys for, or a
///   signature that does not verify, is a `failures` entry and nothing is merged.
/// - Global account data is stored per type; a type never written is `404 M_NOT_FOUND`.
/// - `room_keys/version`: the versions not deleted, the newest current, as Synapse keeps them; `POST` makes the next
///   version, `PUT /{v}` replaces the `auth_data` of an existing one (the body's `version` must name it), `DELETE /{v}`
///   removes it, so the newest left is current again, and the current one and an unknown one are `404 M_NOT_FOUND`
///   when absent. Another device of alice can replace the current version (`replaceBackupAsOtherDevice()`) or delete it
///   (`deleteBackupAsOtherDevice()`).
/// - `PUT /room_keys/keys?version=v` counts the sessions it carries into the current version `v`; a version that does
///   not exist is `404 M_NOT_FOUND` and one that is not current `403 M_WRONG_ROOM_KEYS_VERSION`, as the spec answers.
///
/// Any other request is answered `404 M_UNRECOGNIZED` and recorded (`unserved`), so a test fails on the request it did
/// not expect instead of parking. Calls of a dead crash world never reach the routes (`MemoryHomeserver`).
///
/// The other device's reset (`armOtherDeviceReset()`) stands for `identity_driver.py`'s `full_reset` in merge mode: once
/// armed, the first own-keys query after Fabric's next write of `m.secret_storage.default_key` finds a new identity,
/// published by alice's other device together with a new secret-storage key, the three cross-signing secrets added under
/// it to the documents as they are, and the default switched to it, all before the query is answered.
final class IdentityKeyServer: Sendable {
    /// The homeserver the routes are added to.
    let home: MemoryHomeserver
    /// The model, shared with the routes.
    private let model: IdentityKeyModelBox

    /// The password of the account, which the password stage checks.
    static let password = "alice-reset-password"

    /// A server for `user`, its clock a manual one nobody moves: no route reads the time.
    init(user: UserId) {
        home = MemoryHomeserver(time: ManualTimeSource())
        let model = IdentityKeyModelBox(IdentityKeyModel(user: user.rawValue))
        self.model = model
        for route in Self.routes(model) {
            home.addRoute(route)
        }
    }

    /// Makes the other device reset the identity before the first own-keys query after Fabric's next default-key write.
    func armOtherDeviceReset() {
        model.state.withLock { $0.otherReset = .armed }
    }

    /// Alice's other device creates a backup version of its own, with a key only it holds, which replaces the current one
    /// as another client's reset of the backup does; returns the new version's text.
    func replaceBackupAsOtherDevice() throws -> String {
        let publicKey = try Curve25519PrivateKey.generate().publicKey.base64
        return model.state.withLock { state in
            state.versionCount += 1
            let version = String(state.versionCount)
            state.versions.append(KeyServerBackup(version: version, authData: ["public_key": .string(publicKey)]))
            return version
        }
    }

    /// Alice's other device deletes the current backup version, as another client's Turn Off Key Storage or Delete Backup
    /// does; the newest version left, if any, is current again. Returns the deleted version's text.
    @discardableResult
    func deleteBackupAsOtherDevice() throws -> String {
        try model.state.withLock { state throws(IdentityKeyServerError) in
            guard let current = state.versions.popLast() else {
                throw .noBackup
            }
            return current.version
        }
    }

    /// The versions not deleted, oldest first.
    var backupVersions: [String] {
        model.state.withLock { state in state.versions.map(\.version) }
    }

    /// The other device's reset, once it ran.
    var otherReset: OtherDeviceReset? {
        model.state.withLock { state in
            guard case .done(let reset) = state.otherReset else {
                return nil
            }
            return reset
        }
    }

    /// The account as the server holds it now, for the checker.
    var snapshot: KeyServerSnapshot {
        model.state.withLock { $0.snapshot }
    }

    /// The requests no route serves, as `METHOD path`, oldest first.
    var unserved: [String] {
        model.state.withLock { $0.unserved }
    }

    /// Every request the server received.
    var received: Int {
        home.count(matching: RequestPattern(.get, pathPrefix: "/")) + home.count(matching: RequestPattern(.post, pathPrefix: "/"))
            + home.count(matching: RequestPattern(.put, pathPrefix: "/")) + home.count(matching: RequestPattern(.delete, pathPrefix: "/"))
    }

    /// The routes, in the order the server asks them; the last one answers whatever the others did not.
    private static func routes(_ model: IdentityKeyModelBox) -> [MemoryRoute] {
        let client = "/_matrix/client/v3/"
        func route(_ name: String, _ pattern: RequestPattern, _ answer: @escaping @Sendable (inout IdentityKeyModel, ServerRequest) -> ServerResponse)
            -> MemoryRoute
        {
            MemoryRoute(name, serving: pattern) { request, _ in
                .answer(.response(model.state.withLock { answer(&$0, request) }))
            }
        }
        let fallback = HTTPMethod.allCases.map { method in
            route("keyServer.unserved", RequestPattern(method, pathPrefix: "/")) { state, request in
                state.unserved.append("\(method) \(request.path)")
                return .matrixError(status: 404, errcode: "M_UNRECOGNIZED", message: "the key server does not serve this request")
            }
        }
        return [
            route("keyServer.keysUpload", RequestPattern(.post, client + "keys/upload")) { $0.uploadKeys(body(of: $1)) },
            route("keyServer.keysQuery", RequestPattern(.post, client + "keys/query")) { state, _ in state.queryKeys() },
            route("keyServer.deviceSigning", RequestPattern(.post, client + "keys/device_signing/upload")) { $0.publish(body(of: $1)) },
            route("keyServer.signatures", RequestPattern(.post, client + "keys/signatures/upload")) { $0.sign(body(of: $1)) },
            route("keyServer.accountDataRead", RequestPattern(.get, pathPrefix: client + "user/")) { state, request in
                state.readAccountData(type: accountDataType(of: request))
            },
            route("keyServer.accountDataWrite", RequestPattern(.put, pathPrefix: client + "user/")) { state, request in
                state.writeAccountData(type: accountDataType(of: request), content: body(of: request))
            },
            route("keyServer.currentVersion", RequestPattern(.get, client + "room_keys/version")) { state, _ in state.currentVersion() },
            route("keyServer.createVersion", RequestPattern(.post, client + "room_keys/version")) { $0.createVersion(body(of: $1)) },
            route("keyServer.updateVersion", RequestPattern(.put, pathPrefix: client + "room_keys/version/")) { state, request in
                state.updateVersion(lastSegment(of: request), body(of: request))
            },
            route("keyServer.deleteVersion", RequestPattern(.delete, pathPrefix: client + "room_keys/version/")) { state, request in
                state.deleteVersion(lastSegment(of: request))
            },
            route("keyServer.putRoomKeys", RequestPattern(.put, client + "room_keys/keys")) { state, request in
                state.putRoomKeys(version: request.query.first { $0.name == "version" }?.value, body(of: request))
            },
        ] + fallback
    }

    /// The JSON body of `request`, or `null` when it has none.
    private static func body(of request: ServerRequest) -> JSONValue {
        guard case .bytes(let bytes) = request.body, let parsed = try? JSONDocument.parse(bytes).root.decode(JSONValue.self) else {
            return .null
        }
        return parsed
    }

    /// The account-data type a `/user/{userId}/account_data/{type}` request names, or `nil` for another path.
    private static func accountDataType(of request: ServerRequest) -> String? {
        let segments = request.path.split(separator: "/").map(String.init)
        guard segments.count == 7, segments[5] == "account_data" else {
            return nil
        }
        return segments[6].removingPercentEncoding
    }

    /// The last path segment of `request`, unencoded.
    private static func lastSegment(of request: ServerRequest) -> String {
        let segment = request.path.split(separator: "/").last.map(String.init) ?? ""
        return segment.removingPercentEncoding ?? segment
    }
}

/// The other device's reset: what it published and the key its secrets are under.
struct OtherDeviceReset: Sendable {
    /// Its master public key (unpadded Base64).
    let master: String
    /// The ID of its secret-storage key, which it made the default.
    let keyId: String
    /// The key.
    let key: SecretStorageKey
}

/// The account as a server read shows it: what `checker.py` reads over HTTP.
struct KeyServerSnapshot: Sendable {
    /// The account's user ID text.
    let user: String
    /// The published cross-signing key objects by usage (`master`, `self_signing`, `user_signing`).
    let crossSigning: [String: JSONValue]
    /// Global account data by type.
    let accountData: [String: JSONValue]
    /// The current backup version, when one exists.
    let backup: KeyServerBackup?
}

/// A backup version as the server holds it.
struct KeyServerBackup: Sendable {
    /// The version.
    let version: String
    /// Its `auth_data`.
    let authData: JSONValue
}

/// The model behind a lock, shared by the server and its routes.
private final class IdentityKeyModelBox: Sendable {
    /// The model.
    let state: Mutex<IdentityKeyModel>

    /// A box holding `model`.
    init(_ model: IdentityKeyModel) {
        state = Mutex(model)
    }
}

/// Where the other device's reset stands.
private enum OtherResetPlan {
    /// Nobody asked for one.
    case none
    /// It runs after Fabric's next default-key write.
    case armed
    /// Fabric wrote the default key; the reset runs before the next own-keys query is answered.
    case afterDefaultWrite
    /// It ran.
    case done(OtherDeviceReset)
}

/// What the server knows of its one account.
private struct IdentityKeyModel {
    /// The account's user ID text.
    let user: String
    /// The stored device keys by device ID, with the signatures merged into them.
    var devices: [String: JSONValue] = [:]
    /// One-time keys uploaded per device.
    var oneTimeKeys: [String: Int] = [:]
    /// The published cross-signing keys by usage (`master`, `self_signing`, `user_signing`).
    var crossSigning: [String: JSONValue] = [:]
    /// The sessions of password stages the server opened.
    var sessions: Set<String> = []
    /// The number of sessions opened, for their IDs.
    var sessionCount = 0
    /// Global account data by type.
    var accountData: [String: JSONValue] = [:]
    /// The versions not deleted, oldest first; the last is current.
    var versions: [KeyServerBackup] = []
    /// The sessions uploaded into each version.
    var keyCounts: [String: Int] = [:]
    /// The number of versions created, for their IDs.
    var versionCount = 0
    /// The other device's reset.
    var otherReset = OtherResetPlan.none
    /// The requests no route served.
    var unserved: [String] = []

    /// The usages and their member names in a cross-signing upload.
    static let usages = [
        CrossSigningMember(usage: "master", member: "master_key"), CrossSigningMember(usage: "self_signing", member: "self_signing_key"),
        CrossSigningMember(usage: "user_signing", member: "user_signing_key"),
    ]

    /// The account now.
    var snapshot: KeyServerSnapshot {
        KeyServerSnapshot(user: user, crossSigning: crossSigning, accountData: accountData, backup: versions.last)
    }

    /// `POST /keys/upload`.
    mutating func uploadKeys(_ body: JSONValue) -> ServerResponse {
        if let keys = body.field("device_keys"), let device = keys.field("device_id")?.textValue {
            devices[device] = keys
        }
        let device = body.field("device_keys")?.field("device_id")?.textValue ?? ""
        oneTimeKeys[device, default: 0] += body.field("one_time_keys")?.objectMembers?.count ?? 0
        return .ok(["one_time_key_counts": ["signed_curve25519": .int(oneTimeKeys[device, default: 0])]])
    }

    /// `POST /keys/query` of the own user, running the other device's reset first when it is due.
    mutating func queryKeys() -> ServerResponse {
        if case .afterDefaultWrite = otherReset, let reset = try? resetAsOtherDevice() {
            otherReset = .done(reset)
        }
        let key = JSONKey(user)
        var listed = JSONObject()
        for (device, keys) in devices.sorted(by: { $0.key < $1.key }) {
            listed[JSONKey(device)] = keys
        }
        func published(_ usage: String) -> JSONValue {
            guard let object = crossSigning[usage] else {
                return .object(JSONObject())
            }
            return .object(JSONObject(members: [JSONObject.Member(key: key, value: object)]))
        }
        return .ok([
            "failures": .object(JSONObject()), "device_keys": .object(JSONObject(members: [JSONObject.Member(key: key, value: .object(listed))])),
            "master_keys": published("master"), "self_signing_keys": published("self_signing"), "user_signing_keys": published("user_signing"),
        ])
    }

    /// `POST /keys/device_signing/upload` under MSC3967 and the password stage.
    mutating func publish(_ body: JSONValue) -> ServerResponse {
        let uploaded = Self.usages.compactMap { usage in body.field(usage.member).map { PublishedKey(usage: usage.usage, object: $0) } }
        let unchanged = uploaded.allSatisfy { crossSigning[$0.usage] == $0.object }
        if crossSigning["master"] == nil || unchanged {
            store(uploaded)
            return .ok(.object(JSONObject()))
        }
        guard let auth = body.field("auth") else {
            return challenge(errcode: nil)
        }
        guard let session = auth.field("session")?.textValue, sessions.contains(session), auth.field("type")?.textValue == "m.login.password",
            auth.field("identifier")?.field("user")?.textValue == user, auth.field("password")?.textValue == IdentityKeyServer.password
        else {
            return challenge(errcode: "M_FORBIDDEN")
        }
        sessions.remove(session)
        store(uploaded)
        return .ok(.object(JSONObject()))
    }

    /// Publishes `keys`, each replacing the key of its usage.
    private mutating func store(_ keys: [PublishedKey]) {
        for key in keys {
            crossSigning[key.usage] = key.object
        }
    }

    /// A `401` opening a new password-stage session, with `errcode` when the stage was answered wrongly.
    private mutating func challenge(errcode: String?) -> ServerResponse {
        sessionCount += 1
        let session = "reset-session-\(sessionCount)"
        sessions.insert(session)
        var answer: JSONValue = ["flows": [["stages": ["m.login.password"]]], "params": .object(JSONObject()), "session": .string(session)]
        if let errcode {
            answer = answer.setting("errcode", to: .string(errcode)).setting("error", to: "Invalid password")
        }
        return .json(status: 401, answer)
    }

    /// `POST /keys/signatures/upload`: merges each verifying self-signing signature of a device of the user.
    mutating func sign(_ body: JSONValue) -> ServerResponse {
        var failures = JSONObject()
        for owner in body.objectMembers ?? [] {
            var refused = JSONObject()
            for signed in owner.value.objectMembers ?? [] {
                guard owner.key.rawValue == user, let stored = devices[signed.key.rawValue], verifiesSelfSigning(signed.value, over: stored) else {
                    refused[signed.key] = ["errcode": "M_INVALID_SIGNATURE", "error": "Signature does not verify against the stored key."]
                    continue
                }
                devices[signed.key.rawValue] = Self.merging(signaturesOf: signed.value, into: stored)
            }
            if !refused.members.isEmpty {
                failures[owner.key] = .object(refused)
            }
        }
        return .ok(["failures": .object(failures)])
    }

    /// Whether `uploaded` carries a signature by the published self-signing key over `stored`'s canonical bytes.
    private func verifiesSelfSigning(_ uploaded: JSONValue, over stored: JSONValue) -> Bool {
        guard let selfSigning = Self.publicKey(of: crossSigning["self_signing"]),
            let text = uploaded.field("signatures")?.field(user)?.field("ed25519:\(selfSigning)")?.textValue,
            let key = try? Ed25519PublicKey(base64: selfSigning), let signature = try? Ed25519Signature(base64: text),
            let covered = try? CanonicalJSON.encode(stored.removing(["signatures", "unsigned"]))
        else {
            return false
        }
        return key.verifies(signature, over: covered) == .valid
    }

    /// `GET` of one global account-data type.
    func readAccountData(type: String?) -> ServerResponse {
        guard let type, let content = accountData[type] else {
            return .matrixError(status: 404, errcode: "M_NOT_FOUND", message: "Data not found.")
        }
        return .ok(content)
    }

    /// `PUT` of one global account-data type; Fabric's default-key write moves the other device's reset on.
    mutating func writeAccountData(type: String?, content: JSONValue) -> ServerResponse {
        guard let type else {
            return .matrixError(status: 404, errcode: "M_UNRECOGNIZED", message: "not a global account-data path")
        }
        accountData[type] = content
        if type == "m.secret_storage.default_key", case .armed = otherReset {
            otherReset = .afterDefaultWrite
        }
        return .ok(.object(JSONObject()))
    }

    /// `GET /room_keys/version`.
    func currentVersion() -> ServerResponse {
        guard let backup = versions.last else {
            return .matrixError(status: 404, errcode: "M_NOT_FOUND", message: "No backup found.")
        }
        let count = keyCounts[backup.version, default: 0]
        return .ok([
            "algorithm": "m.megolm_backup.v1.curve25519-aes-sha2", "auth_data": backup.authData, "count": .int(count),
            "etag": .string(String(count)), "version": .string(backup.version),
        ])
    }

    /// `POST /room_keys/version`.
    mutating func createVersion(_ body: JSONValue) -> ServerResponse {
        versionCount += 1
        let version = String(versionCount)
        versions.append(KeyServerBackup(version: version, authData: body.field("auth_data") ?? .object(JSONObject())))
        return .ok(["version": .string(version)])
    }

    /// `PUT /room_keys/version/{version}`.
    mutating func updateVersion(_ version: String, _ body: JSONValue) -> ServerResponse {
        guard let index = versions.firstIndex(where: { $0.version == version }) else {
            return .matrixError(status: 404, errcode: "M_NOT_FOUND", message: "Tried to update nonexistent backup.")
        }
        guard body.field("version")?.textValue == version, let authData = body.field("auth_data") else {
            return .matrixError(status: 400, errcode: "M_INVALID_PARAM", message: "The version in the body does not match.")
        }
        versions[index] = KeyServerBackup(version: version, authData: authData)
        return .ok(.object(JSONObject()))
    }

    /// `DELETE /room_keys/version/{version}`.
    mutating func deleteVersion(_ version: String) -> ServerResponse {
        guard let index = versions.firstIndex(where: { $0.version == version }) else {
            return .matrixError(status: 404, errcode: "M_NOT_FOUND", message: "Unknown backup version")
        }
        versions.remove(at: index)
        return .ok(.object(JSONObject()))
    }

    /// `PUT /room_keys/keys?version=v`.
    mutating func putRoomKeys(version: String?, _ body: JSONValue) -> ServerResponse {
        guard let version, versions.contains(where: { $0.version == version }) else {
            return .matrixError(status: 404, errcode: "M_NOT_FOUND", message: "Unknown backup version")
        }
        guard let current = versions.last, current.version == version else {
            return .json(
                status: 403,
                ["errcode": "M_WRONG_ROOM_KEYS_VERSION", "error": "Wrong backup version.", "current_version": .string(versions.last?.version ?? "")])
        }
        let rooms = body.field("rooms")?.objectMembers ?? []
        let sessions = rooms.reduce(0) { $0 + ($1.value.field("sessions")?.objectMembers?.count ?? 0) }
        keyCounts[version, default: 0] += sessions
        let count = keyCounts[version, default: 0]
        return .ok(["count": .int(count), "etag": .string(String(count))])
    }

    /// The other device's `full_reset` in merge mode: a new identity published, a new secret-storage key described, the
    /// three cross-signing secrets added under it to the documents as they are, and the default switched to it.
    private mutating func resetAsOtherDevice() throws -> OtherDeviceReset {
        let seeds = try Self.usages.map { usage in OtherSeed(usage: usage.usage, key: try Ed25519PrivateKey.generate()) }
        guard let master = seeds.first(where: { $0.usage == "master" })?.key else {
            throw IdentityKeyServerError.noMaster
        }
        let masterId = "ed25519:\(master.publicKey.base64)"
        for seed in seeds {
            var object: JSONValue = [
                "user_id": .string(user), "usage": .array([.string(seed.usage)]),
                "keys": .object(JSONObject(members: [JSONObject.Member(key: JSONKey("ed25519:\(seed.key.publicKey.base64)"), value: .string(seed.key.publicKey.base64))])),
            ]
            if seed.usage != "master" {
                let signature = try master.sign(try CanonicalJSON.encode(object))
                object = object.setting("signatures", to: .members([ModelMember(user, .members([ModelMember(masterId, .string(signature.base64))]))]))
            }
            crossSigning[seed.usage] = object
        }
        let key = SecretStorageKey.generate()
        let keyId = "OTHERDEVICEKEY\(versionCount)\(sessionCount)"
        let check = try SecretStorageCipher.keyCheck(for: key)
        accountData["m.secret_storage.key.\(keyId)"] = [
            "algorithm": "m.secret_storage.v1.aes-hmac-sha2", "iv": .string(check.ivBase64), "mac": .string(check.macBase64),
        ]
        for seed in seeds {
            let name = "m.cross_signing.\(seed.usage)"
            let plaintext = seed.key.seed.withSecretBytes { Base64.encode($0) }
            let sealed = try SecretStorageCipher.encrypt(SecretBytes(Array(plaintext.utf8)), name: name, key: key)
            let entry: JSONValue = ["iv": .string(sealed.ivBase64), "ciphertext": .string(sealed.ciphertextBase64), "mac": .string(sealed.macBase64)]
            let current = accountData[name] ?? .object(JSONObject())
            let encrypted = (current.field("encrypted") ?? .object(JSONObject())).setting(keyId, to: entry)
            accountData[name] = current.setting("encrypted", to: encrypted)
        }
        accountData["m.secret_storage.default_key"] = ["key": .string(keyId)]
        return OtherDeviceReset(master: master.publicKey.base64, keyId: keyId, key: key)
    }

    /// The Base64 public key of a cross-signing key object.
    static func publicKey(of object: JSONValue?) -> String? {
        object?.field("keys")?.objectMembers?.first?.value.textValue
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

/// A usage of a cross-signing key and the member of an upload that carries it.
private struct CrossSigningMember: Sendable {
    /// `master`, `self_signing` or `user_signing`.
    let usage: String
    /// `master_key`, `self_signing_key` or `user_signing_key`.
    let member: String
}

/// One key of a cross-signing upload.
private struct PublishedKey {
    /// Its usage.
    let usage: String
    /// The key object as uploaded.
    let object: JSONValue
}

/// One key the other device generated.
private struct OtherSeed {
    /// Its usage.
    let usage: String
    /// The key.
    let key: Ed25519PrivateKey
}

/// Why the other device's change could not be made.
enum IdentityKeyServerError: Error {
    /// No master key was generated.
    case noMaster
    /// The server holds no backup version to delete.
    case noBackup
}

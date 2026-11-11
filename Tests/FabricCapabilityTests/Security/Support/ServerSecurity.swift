import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// What tuwunel holds of a user's keys, devices and backup, read straight from it with a member's token and decoded
/// here, apart from Fabric's request and trust code (PLAN W15.2): the server side every security capability test reads
/// its effect at.
extension CapabilityServer {
    /// `user`'s published cross-signing keys and `device`'s signatures, as `/keys/query` answers `reader`.
    func publishedKeys(of user: UserId, device: DeviceId, as reader: TestAccount) async throws -> PublishedKeys {
        let path = "/_matrix/client/v3/keys/query"
        let body: JSONValue = ["device_keys": .object(JSONObject(members: [JSONObject.Member(key: JSONKey(user.rawValue), value: .array([]))]))]
        let response = try await tenant.request(RawAdminRequest(method: .post, path: path, body: body), as: reader)
            .requiring(status: 200..<300, path: path)
        let root = try response.document().root
        let key = JSONKey(user.rawValue)
        return try SecurityDecoding.decoded("the keys/query answer") { () throws(JSONDecodingError) in
            let master = try root["master_keys"]?[key].map { view throws(JSONDecodingError) in try CrossSigningKeyObject(json: view) }
            let selfSigning = try root["self_signing_keys"]?[key].map { view throws(JSONDecodingError) in try CrossSigningKeyObject(json: view) }
            let userSigning = try root["user_signing_keys"]?[key].map { view throws(JSONDecodingError) in try CrossSigningKeyObject(json: view) }
            let deviceObject = root["device_keys"]?[key]?[JSONKey(device.rawValue)]
            let signatures = try deviceObject?["signatures"]?[key]?.members().map(\.key.rawValue).sorted()
            let deviceKey = try deviceObject?["keys"]?.decodeIfPresent(String.self, at: JSONKey("ed25519:\(device.rawValue)"))
            let devices = try root["device_keys"]?[key]?.members().map(\.key.rawValue).sorted() ?? []
            return PublishedKeys(
                master: master, selfSigning: selfSigning, userSigning: userSigning, deviceListed: deviceObject != nil,
                deviceSignatures: signatures ?? [], deviceKey: deviceKey, devices: devices)
        }
    }

    /// The devices `GET /devices` lists for `account`'s user, with their names.
    func namedDevices(of account: TestAccount) async throws -> [ServerDevice] {
        let path = "/_matrix/client/v3/devices"
        let response = try await tenant.request(RawAdminRequest(method: .get, path: path), as: account).requiring(status: 200..<300, path: path)
        let root = try response.document().root
        return try SecurityDecoding.decoded("the devices answer") { () throws(JSONDecodingError) in
            try root.member("devices").elements().map { view throws(JSONDecodingError) in
                ServerDevice(id: try view.decode(DeviceId.self, at: "device_id"), name: (try? view.decode(String.self, at: "display_name")))
            }
            .sorted { $0.id.rawValue < $1.id.rawValue }
        }
    }

    /// The current key backup version as `GET /room_keys/version` answers `account`, nil when the server holds none.
    func backupVersion(as account: TestAccount) async throws -> ServerBackup? {
        let path = "/_matrix/client/v3/room_keys/version"
        let response = try await tenant.request(RawAdminRequest(method: .get, path: path), as: account)
        if response.status == 404 {
            return nil
        }
        let root = try response.requiring(status: 200..<300, path: path).document().root
        return try SecurityDecoding.decoded("the backup version") { () throws(JSONDecodingError) in
            ServerBackup(
                version: try root.decode(String.self, at: "version"), algorithm: try root.decode(String.self, at: "algorithm"),
                count: try root.decode(Int64.self, at: "count"))
        }
    }

    /// The room keys the backup `version` holds for `room`, by session ID, as `GET /room_keys/keys/{roomId}` answers.
    func backedUpSessions(in room: RoomId, version: String, as account: TestAccount) async throws -> [String] {
        let path = "/_matrix/client/v3/room_keys/keys/\(SecurityDecoding.escaped(room.rawValue))"
        let response = try await tenant.request(RawAdminRequest(method: .get, path: path, query: ["version": version]), as: account)
            .requiring(status: 200..<300, path: path)
        let root = try response.document().root
        return try SecurityDecoding.decoded("the backed-up room keys") { () throws(JSONDecodingError) in
            try root.member("sessions").members().map(\.key.rawValue).sorted()
        }
    }
}

/// One cross-signing key as `/keys/query` lists it.
struct CrossSigningKeyObject: Sendable, Equatable {
    /// Its Ed25519 public key, unpadded Base64 (empty when the object lists none, which no signature names).
    let key: String
    /// Its usages.
    let usage: [String]
    /// The key IDs of the signatures it carries by its own user.
    let signatures: [String]
    /// The key IDs of the signatures it carries, by signing user: another user's appear only to that user (their
    /// user-signing key's signature of this key, spec "Cross-signing").
    let signers: [String: [String]]

    /// The key of a `/keys/query` cross-signing object.
    init(json: JSONView) throws(JSONDecodingError) {
        let user = JSONKey(try json.decode(String.self, at: "user_id"))
        key = try json.member("keys").members().first.map { member throws(JSONDecodingError) in try member.value.decode(String.self) } ?? ""
        usage = try json.decode([String].self, at: "usage")
        signatures = try json["signatures"]?[user]?.members().map(\.key.rawValue).sorted() ?? []
        var signers: [String: [String]] = [:]
        for signer in try json["signatures"]?.members() ?? [] {
            signers[signer.key.rawValue] = try signer.value.members().map(\.key.rawValue).sorted()
        }
        self.signers = signers
    }
}

/// What `/keys/query` publishes for one user and one of their devices.
struct PublishedKeys: Sendable, Equatable {
    /// The master key, if any.
    let master: CrossSigningKeyObject?
    /// The self-signing key, if any.
    let selfSigning: CrossSigningKeyObject?
    /// The user-signing key, if any (listed only to the user themselves).
    let userSigning: CrossSigningKeyObject?
    /// Whether the device is listed.
    let deviceListed: Bool
    /// The key IDs of the signatures the device's keys carry by its own user (its own device key and any cross-signing
    /// key).
    let deviceSignatures: [String]
    /// The device's Ed25519 key, unpadded Base64, when it is listed.
    let deviceKey: String?
    /// The IDs of every device of the user the server lists.
    let devices: [String]

    /// Whether the device carries the self-signing key's signature.
    var deviceSignedBySelfSigning: Bool {
        selfSigning.map { deviceSignatures.contains("ed25519:\($0.key)") } ?? false
    }
}

/// One device as `GET /devices` lists it.
struct ServerDevice: Sendable, Equatable {
    /// The device.
    let id: DeviceId
    /// Its display name.
    let name: String?
}

/// The current key backup version as the server answers it.
struct ServerBackup: Sendable, Equatable {
    /// The version.
    let version: String
    /// Its algorithm.
    let algorithm: String
    /// How many room keys it holds.
    let count: Int64
}

/// A recovery key's raw 32 bytes, decoded from its text by the spec's rules alone (`end_to_end_encryption.md` "Key
/// representation": Base58 of `0x8B 0x01`, the key, and a parity byte that XORs everything to zero), so the checker can
/// judge the secret storage with the key the user was shown rather than with anything Fabric decoded.
enum RecoveryKeyBytes {
    /// The Base58 alphabet.
    private static let alphabet = Array("123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz")

    /// The key's bytes, unpadded Base64, or nil when the text is no recovery key.
    static func base64(of text: String) -> String? {
        var number: [UInt8] = []
        for character in text where !character.isWhitespace {
            guard let digit = alphabet.firstIndex(of: character) else {
                return nil
            }
            var carry = digit
            for index in number.indices.reversed() {
                carry += Int(number[index]) * 58
                number[index] = UInt8(carry & 0xff)
                carry >>= 8
            }
            while carry > 0 {
                number.insert(UInt8(carry & 0xff), at: 0)
                carry >>= 8
            }
        }
        guard number.count == 35, number[0] == 0x8b, number[1] == 0x01, number.reduce(0, ^) == 0 else {
            return nil
        }
        return Data(number[2..<34]).base64EncodedString().replacingOccurrences(of: "=", with: "")
    }
}

/// EI's independent consistency checker (`Tests/Peers/EI/checker.py`, EI 4.1 level L3) for one user: it reads the
/// user's identity, secret storage and backup from tuwunel with its own token and judges them from the spec text, so a
/// capability test's verdict on recovery and backup never comes from Fabric.
struct SecretStorageChecker: Sendable {
    /// The JSON-line connection.
    let peer: JSONLinePeer

    /// Runs `body` with a checker reading as `reader` (a device of the user) on `server`, stopping it afterwards.
    static func with<Result: Sendable>(
        _ reader: TestAccount, on server: CapabilityServer, _ body: (SecretStorageChecker) async throws -> Result
    ) async throws -> Result {
        let environment = HarnessEnvironment.current
        let directory = try await HarnessPool.shared.allocateDirectory(suite: "capability-checker")
        let script = environment.peersDirectory.appending(path: "EI/checker.py", directoryHint: .notDirectory)
        let process = try ManagedProcess.launch(
            ProcessSpec(
                name: "capability-checker", executable: environment.python, arguments: [script.path(percentEncoded: false)],
                environment: ["PYTHONUNBUFFERED": "1", "PYTHONDONTWRITEBYTECODE": "1", "TMPDIR": directory.path(percentEncoded: false)],
                logFile: directory.appending(path: "capability-checker.log", directoryHint: .notDirectory), input: .commands, output: .lines))
        let checker = SecretStorageChecker(peer: JSONLinePeer(process: process))
        do {
            _ = try await checker.peer.send(
                "configure",
                [
                    "base_url": .string(server.tenant.serverURL.absoluteString), "user_id": .string(reader.userID.rawValue),
                    "access_token": .string(reader.accessToken),
                ])
            let result = try await body(checker)
            await checker.peer.stop()
            return result
        } catch {
            await checker.peer.stop()
            throw error
        }
    }

    /// The checker's verdict with `key` (unpadded Base64) as the only secret-storage key the user holds.
    func check(key: String) async throws -> CheckerVerdict {
        try await check(["keys": .array([.string(key)])])
    }

    /// The checker's verdict with the key `passphrase` derives (by the default key's description, spec "Deriving keys
    /// from passphrases") as the only secret-storage key the user holds.
    func check(passphrase: String) async throws -> CheckerVerdict {
        try await check(["passphrases": .array([.string(passphrase)])])
    }

    /// The checker's verdict with the keys `arguments` name.
    private func check(_ arguments: JSONValue) async throws -> CheckerVerdict {
        let result = try await peer.send("check", arguments)
        return try SecurityDecoding.decoded("the checker's verdict") { () throws(JSONDecodingError) in
            var matching: [String: Bool] = [:]
            for secret in try result.member("secrets").members() {
                matching[secret.key.rawValue] = try secret.value.decode(Bool.self, at: "matches")
            }
            let backup = result["backup"].flatMap { $0.isNull ? nil : $0 }
            return CheckerVerdict(
                consistent: try result.decode(Bool.self, at: "consistent"), problems: try result.decode([String].self, at: "problems"),
                secretsMatching: matching, backupSignedByMaster: try backup?.decode(Bool.self, at: "signed_by_master"))
        }
    }
}

/// The checker's verdict on the user's secret storage and backup.
struct CheckerVerdict: Sendable, Equatable {
    /// Every rule held.
    let consistent: Bool
    /// What did not hold.
    let problems: [String]
    /// Whether each secret's copy under the default key decrypts to the private key of its published public key.
    let secretsMatching: [String: Bool]
    /// Whether the backup version's auth data carries a valid signature by the published master key; nil without one.
    let backupSignedByMaster: Bool?
}

/// Decoding and path helpers of the security capability tests' own reads.
enum SecurityDecoding {
    /// Runs a decoding step, a decoding error becoming the harness's malformed answer naming `what`.
    static func decoded<Value>(_ what: String, _ body: () throws(JSONDecodingError) -> Value) throws(HarnessFailure) -> Value {
        do {
            return try body()
        } catch {
            throw .malformed(what: what, reason: "\(error)")
        }
    }

    /// `text` percent-encoded for one path segment.
    static func escaped(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? text
    }
}

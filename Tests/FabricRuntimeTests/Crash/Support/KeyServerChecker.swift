import CryptoKit
import FabricCore
import FabricCrypto
import FabricJSON
import FabricTestServer
import Foundation

/// `checker.py`'s rules (EI 4.1 level L3, 4.2, 4.4; C67, C71) over the key server's state, for the in-process crash
/// matrix: the configuration is consistent when
///
/// - the default key is one of the keys the test gave and passes its description's check;
/// - every cross-signing secret has a copy under the default key that decrypts to the private key of the published
///   public key of its role, and no copy under any other key ID;
/// - when a backup version exists: its `auth_data` carries a valid signature by the published master key, and the
///   `m.megolm_backup.v1` copy under the default key decrypts to the private key of the version's public key, with no
///   copy under any other key ID.
///
/// The problems are worded as `checker.py` words them. Keys are derived and signatures verified with CryptoKit, not with
/// Fabric's key types; the secret-storage cipher is FabricCrypto's (the two tuwunel cases keep `checker.py`'s own).
enum KeyServerChecker {
    /// The cross-signing secrets by usage.
    private static let crossSigning = ["master", "self_signing", "user_signing"]
    /// The backup key's secret.
    private static let backupSecret = "m.megolm_backup.v1"

    /// The report on `snapshot` given the secret-storage keys the test knows.
    static func check(_ snapshot: KeyServerSnapshot, keys: [SecretStorageKey]) -> KeyServerReport {
        var problems: [String] = []
        var keyIds: [String: [String]] = [:]
        let published = snapshot.crossSigning.mapValues { $0.field("keys")?.objectMembers?.first?.value.textValue ?? "" }
        let defaultId = snapshot.accountData["m.secret_storage.default_key"]?.field("key")?.textValue
        var defaultKey: SecretStorageKey?
        if let defaultId {
            let description = snapshot.accountData["m.secret_storage.key.\(defaultId)"]
            defaultKey = keys.first { key in
                guard let iv = description?.field("iv")?.textValue, let mac = description?.field("mac")?.textValue,
                    let check = try? SecretStorageKeyCheck(ivBase64: iv, macBase64: mac)
                else {
                    return false
                }
                return (try? SecretStorageCipher.verify(check, key: key)) == .equal
            }
            if defaultKey == nil {
                problems.append("no given key is the default key")
            }
        } else {
            problems.append("no default key")
        }
        let opening = Opening(accountData: snapshot.accountData, defaultId: defaultId, defaultKey: defaultKey)
        for usage in crossSigning {
            let name = "m.cross_signing.\(usage)"
            keyIds[name] = opening.judge(name, expecting: published[usage], derive: Self.edPublic, problems: &problems)
        }
        var backup: KeyServerCheckedBackup?
        if let version = snapshot.backup {
            let signed = Self.signedByMaster(version.authData, master: published["master"], user: snapshot.user)
            if !signed {
                problems.append("backup version not signed by the published master key")
            }
            keyIds[backupSecret] = opening.judge(
                backupSecret, expecting: version.authData.field("public_key")?.textValue, derive: Self.xPublic, problems: &problems)
            backup = KeyServerCheckedBackup(version: version.version, signedByMaster: signed)
        }
        return KeyServerReport(
            problems: problems, defaultKey: defaultId, master: published["master"], keyIds: keyIds, backup: backup)
    }

    /// Whether `authData` carries a signature by `master` that verifies over its canonical bytes.
    private static func signedByMaster(_ authData: JSONValue, master: String?, user: String) -> Bool {
        guard let master, let text = authData.field("signatures")?.field(user)?.field("ed25519:\(master)")?.textValue,
            let key = try? Curve25519.Signing.PublicKey(rawRepresentation: Self.bytes(master)),
            let covered = try? CanonicalJSON.encode(authData.removing(["signatures", "unsigned"]))
        else {
            return false
        }
        return key.isValidSignature(Self.bytes(text), for: covered)
    }

    /// The Ed25519 public key of a seed, unpadded Base64.
    private static func edPublic(_ seed: [UInt8]) -> String? {
        (try? Curve25519.Signing.PrivateKey(rawRepresentation: seed)).map { Self.text($0.publicKey.rawRepresentation) }
    }

    /// The X25519 public key of a private key, unpadded Base64.
    private static func xPublic(_ secret: [UInt8]) -> String? {
        (try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: secret)).map { Self.text($0.publicKey.rawRepresentation) }
    }

    /// Unpadded Base64 of `data`.
    private static func text(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "=", with: "")
    }

    /// The bytes of unpadded Base64, empty when it is not Base64.
    static func bytes(_ text: String) -> Data {
        Data(base64Encoded: text + String(repeating: "=", count: (4 - text.count % 4) % 4)) ?? Data()
    }
}

/// Opening secrets with the default key.
private struct Opening {
    /// Global account data by type.
    let accountData: [String: JSONValue]
    /// The default key's ID.
    let defaultId: String?
    /// The default key, when a given key is it.
    let defaultKey: SecretStorageKey?

    /// The key IDs of secret `name`, adding a problem for a copy under another key, a missing copy under the default key,
    /// or a copy that does not derive `expected`.
    func judge(_ name: String, expecting expected: String?, derive: ([UInt8]) -> String?, problems: inout [String]) -> [String] {
        let encrypted = accountData[name]?.field("encrypted")?.objectMembers ?? []
        let ids = encrypted.map(\.key.rawValue).sorted()
        let others = ids.filter { $0 != defaultId }
        if !others.isEmpty {
            problems.append("\(name) has copies under other keys \(others)")
        }
        guard let defaultId, let entry = encrypted.first(where: { $0.key.rawValue == defaultId })?.value else {
            problems.append("\(name) has no copy under the default key")
            return ids
        }
        guard let defaultKey else {
            return ids
        }
        let derived = open(entry, name: name, key: defaultKey).flatMap(derive)
        if derived == nil || derived != expected {
            problems.append("\(name) under the default key does not derive the published key")
        }
        return ids
    }

    /// The 32-byte secret `entry` holds, or `nil` when the MAC fails or the plaintext is not Base64 of 32 bytes.
    private func open(_ entry: JSONValue, name: String, key: SecretStorageKey) -> [UInt8]? {
        guard let iv = entry.field("iv")?.textValue, let ciphertext = entry.field("ciphertext")?.textValue, let mac = entry.field("mac")?.textValue,
            let sealed = try? SecretStorageCiphertext(ivBase64: iv, ciphertextBase64: ciphertext, macBase64: mac),
            let plaintext = try? SecretStorageCipher.decrypt(sealed, name: name, key: key)
        else {
            return nil
        }
        let secret = [UInt8](KeyServerChecker.bytes(plaintext.withSecretBytes { String(decoding: $0, as: UTF8.self) }))
        return secret.count == 32 ? secret : nil
    }
}

/// The checker's verdict on the account.
struct KeyServerReport: Sendable {
    /// What is wrong, in the checker's words.
    let problems: [String]
    /// The default key ID the server names.
    let defaultKey: String?
    /// The published master key.
    let master: String?
    /// The key IDs of each secret.
    let keyIds: [String: [String]]
    /// The backup version and whether the master key signed it.
    let backup: KeyServerCheckedBackup?

    /// Whether the configuration is consistent.
    var consistent: Bool { problems.isEmpty }
}

/// The backup as the checker saw it.
struct KeyServerCheckedBackup: Sendable, Equatable {
    /// The version.
    let version: String
    /// Whether the published master key signed its auth data.
    let signedByMaster: Bool
}

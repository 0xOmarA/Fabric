internal import FabricCore
package import FabricJSON
package import FabricProtocol

/// A secret-storage key's identifier: the `<id>` of `m.secret_storage.key.<id>` and a key of a secret's
/// `encrypted` map (spec `secrets.md`, EI 1.25).
///
/// Validated once, so no patch or verdict can name an empty key ID, which would address the description
/// document `m.secret_storage.key.` and an `encrypted` entry no client can open. Ordered by bytes, so a set of
/// key IDs (a stale set frozen in a payload) encodes in one order whatever process wrote it.
///
/// ```swift
/// let id = try SecretStorageKeyId("Kr3fZqU8")
/// let generated = SecretStorageKeyId.generate()
/// ```
package struct SecretStorageKeyId: Sendable, Hashable, Comparable, JSONCodable, CustomStringConvertible {
    /// The key ID text.
    package let rawValue: String

    /// The length of key IDs Fabric generates.
    static let generatedLength = 32

    /// Validates a key ID: non-empty and without NUL.
    package init(_ rawValue: String) throws(SecretStorageValueError) {
        guard !rawValue.isEmpty, !rawValue.utf8.contains(0) else {
            throw .invalidKeyId
        }
        self.rawValue = rawValue
    }

    /// Decodes a key ID from a JSON string.
    package init(json: JSONView) throws(JSONDecodingError) {
        let text = try json.string()
        do {
            try self.init(text)
        } catch {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.secretStorage.keyId")))
        }
    }

    /// A fresh key ID of 32 random letters and digits from the system CSPRNG, as other clients generate them.
    package static func generate() -> SecretStorageKeyId {
        var generator = SystemRandomNumberGenerator()
        return generate(using: &generator)
    }

    /// A fresh key ID drawn from `generator`.
    package static func generate(using generator: inout some RandomNumberGenerator) -> SecretStorageKeyId {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
        let text = String((0..<generatedLength).map { _ in alphabet[Int(generator.next(upperBound: UInt64(alphabet.count)))] })
        return SecretStorageKeyId(validated: text)
    }

    /// The key ID as a JSON string.
    package func jsonValue() -> JSONValue { .string(rawValue) }

    /// Orders by bytes.
    package static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue.utf8.lexicographicallyPrecedes(rhs.rawValue.utf8)
    }

    /// Key IDs are random identifiers, not secrets; they log `.public` in counts and verdicts.
    package var description: String { rawValue }

    /// The object key the ID is stored under in an `encrypted` map.
    var objectKey: JSONKey { JSONKey(rawValue) }

    /// Wraps text known to be valid.
    private init(validated rawValue: String) {
        self.rawValue = rawValue
    }
}

/// One account-data document of secret storage (EI 1.25), the unit DC's shared-document lane edits.
///
/// Each document is global account data; the case says which, so an editor can never be asked to write a
/// secret patch to the default-key pointer or the other way round.
package enum SecretStorageDocument: Sendable, Hashable, JSONCodable {
    /// `m.secret_storage.default_key`.
    case defaultKey
    /// `m.secret_storage.key.<id>`.
    case keyDescription(SecretStorageKeyId)
    /// A secret's document, such as `m.cross_signing.master` or `m.megolm_backup.v1`.
    case secret(SecretName)
    /// `m.key_backup`, the user's backup preference (S8).
    case keyBackup

    /// The account-data event type of the document.
    package var eventType: String {
        switch self {
        case .defaultKey: "m.secret_storage.default_key"
        case .keyDescription(let id): "m.secret_storage.key.\(id.rawValue)"
        case .secret(let name): name.wireValue
        case .keyBackup: "m.key_backup"
        }
    }

    /// Decodes `["defaultKey"]`, `["keyDescription", id]`, `["secret", name]` or `["keyBackup"]`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let parts = try json.elements()
        guard let head = parts.first else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.secretStorage.document")))
        }
        switch (try head.string(), parts.count) {
        case ("defaultKey", 1): self = .defaultKey
        case ("keyDescription", 2): self = .keyDescription(try SecretStorageKeyId(json: parts[1]))
        case ("secret", 2): self = .secret(try SecretName(json: parts[1]))
        case ("keyBackup", 1): self = .keyBackup
        default: throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.secretStorage.document")))
        }
    }

    /// Encodes the tagged form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .defaultKey: ["defaultKey"]
        case .keyDescription(let id): ["keyDescription", id.jsonValue()]
        case .secret(let name): ["secret", .string(name.wireValue)]
        case .keyBackup: ["keyBackup"]
        }
    }
}

/// The secrets Fabric itself keeps in secret storage, in the order operations write them.
extension SecretName {
    /// The three cross-signing secrets.
    package static let crossSigning: [SecretName] = [.crossSigningMaster, .crossSigningSelfSigning, .crossSigningUserSigning]

    /// Every secret Fabric holds a private key for: the cross-signing secrets and the backup key.
    package static let held: [SecretName] = crossSigning + [.megolmBackupV1]
}

/// Why a secret-storage value was refused.
package enum SecretStorageValueError: Error, Sendable, Equatable {
    /// A key ID that is empty or contains NUL.
    case invalidKeyId
}

internal import FabricCore
package import FabricCrypto
package import FabricJSON
package import FabricProtocol
package import FabricStore

/// The journaled identity operations (EI 1.28): long sequences across the network, each an intent of
/// `e2ee.identityOperation` on `.serial(.accountSecurity)` whose generated material is committed sealed before
/// the first request and whose steps resume after any crash (Law 3, C67).
///
/// The parameters a case carries are public (passphrase salts and iteration counts, consent counts, key IDs);
/// every secret an operation needs is in its sealed material (`identity_operation.material`).
///
/// `removeOtherCopies` is the journaled form of the configuration verdict's "Remove the other copies" repair
/// (EI 1.26 `secretAlsoEncryptedUnderOtherKeys`), which needs no key; `changeRecoveryKey` carries whether it
/// moves to a new key or re-encrypts the held secrets under the current default (the repair of
/// `secretEncryptedWithNonDefaultKey`, `crossSigningMissingFromSecretStorage` and
/// `backupKeyMissingFromSecretStorage`).
///
/// ```swift
/// let kind = IdentityOperationKind.setupRecovery(.random)
/// ```
package enum IdentityOperationKind: Sendable, Equatable, JSONCodable {
    /// No identity exists: create cross-signing keys silently.
    case bootstrapCrossSigning
    /// Create a secret-storage key (random or passphrase) and store the held secrets.
    case setupRecovery(RecoveryKeyChoice)
    /// Replace the default secret-storage key, re-encrypting every held secret first, or re-encrypt the held
    /// secrets under the current default.
    case changeRecoveryKey(RecoveryKeyChange)
    /// A device adopts the existing identity after a valid recovery key.
    case adoptIdentity
    /// A device adopts only the backup key from `m.megolm_backup.v1` under the key the user entered, when it opens the
    /// current version: the repair that obtains the backup key from an older recovery key, whose cross-signing copies
    /// are gone or belong to a replaced identity (EI 1.26 `secretEncryptedWithNonDefaultKey(m.megolm_backup.v1, O)`,
    /// 1.28 step 12 c).
    case adoptBackupKey
    /// Create a backup version (user action).
    case enableBackup
    /// Turn key backup off (user action): only `m.key_backup` becomes `{enabled: false}`; no backup version and no
    /// `m.megolm_backup.v1` entry is touched (spec "Server-side key backups": the flag is all a client MUST write;
    /// C73: a backup is never deleted unexpectedly). Turning it on again is `enableBackup`, which adopts the version
    /// it finds.
    case disableBackup
    /// Replace the backup version (user action, consent rules of EI 1.27).
    case resetBackup(BackupResetConsent)
    /// Replace the whole identity (user action, UIA).
    case resetIdentity
    /// Remove a secret's copies under other key IDs (the user confirmed; no key needed).
    case removeOtherCopies(SecretName, [SecretStorageKeyId])

    /// The persisted code of `identity_operation.kind`.
    var code: IdentityOperationCode {
        switch self {
        case .bootstrapCrossSigning: .bootstrapCrossSigning
        case .setupRecovery: .setupRecovery
        case .changeRecoveryKey: .changeRecoveryKey
        case .adoptIdentity: .adoptIdentity
        case .adoptBackupKey: .adoptBackupKey
        case .enableBackup: .enableBackup
        case .disableBackup: .disableBackup
        case .resetBackup: .resetBackup
        case .resetIdentity: .resetIdentity
        case .removeOtherCopies: .removeOtherCopies
        }
    }

    /// Decodes the tagged form.
    package init(json: JSONView) throws(JSONDecodingError) {
        let parts = try json.elements()
        guard let head = parts.first else {
            throw Self.violation
        }
        switch (try head.string(), parts.count) {
        case ("bootstrapCrossSigning", 1): self = .bootstrapCrossSigning
        case ("setupRecovery", 2): self = .setupRecovery(try RecoveryKeyChoice(json: parts[1]))
        case ("changeRecoveryKey", 2): self = .changeRecoveryKey(try RecoveryKeyChange(json: parts[1]))
        case ("adoptIdentity", 1): self = .adoptIdentity
        case ("adoptBackupKey", 1): self = .adoptBackupKey
        case ("enableBackup", 1): self = .enableBackup
        case ("disableBackup", 1): self = .disableBackup
        case ("resetBackup", 2): self = .resetBackup(try BackupResetConsent(json: parts[1]))
        case ("resetIdentity", 1): self = .resetIdentity
        case ("removeOtherCopies", 3):
            self = .removeOtherCopies(try SecretName(json: parts[1]), try [SecretStorageKeyId](json: parts[2]))
        default: throw Self.violation
        }
    }

    /// Encodes `[tag, parameters...]`.
    package func jsonValue() -> JSONValue {
        switch self {
        case .bootstrapCrossSigning: ["bootstrapCrossSigning"]
        case .setupRecovery(let choice): ["setupRecovery", choice.jsonValue()]
        case .changeRecoveryKey(let change): ["changeRecoveryKey", change.jsonValue()]
        case .adoptIdentity: ["adoptIdentity"]
        case .adoptBackupKey: ["adoptBackupKey"]
        case .enableBackup: ["enableBackup"]
        case .disableBackup: ["disableBackup"]
        case .resetBackup(let consent): ["resetBackup", consent.jsonValue()]
        case .resetIdentity: ["resetIdentity"]
        case .removeOtherCopies(let secret, let ids): ["removeOtherCopies", .string(secret.wireValue), .array(ids.map { $0.jsonValue() })]
        }
    }

    /// The failure of a stored kind this build cannot read.
    private static var violation: JSONDecodingError {
        JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.identityOperation.kind")))
    }
}

/// How a new secret-storage key is made (EI 1.25): its public description parameters; the key itself is in the
/// operation's material.
package enum RecoveryKeyChoice: Sendable, Equatable, JSONCodable {
    /// A random key, shown once as a recovery key.
    case random
    /// A key derived from a passphrase with these PBKDF2 parameters.
    case passphrase(PassphraseParameters)

    /// Decodes `["random"]` or `["passphrase", parameters]`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let parts = try json.elements()
        switch (try parts.first?.string(), parts.count) {
        case ("random", 1): self = .random
        case ("passphrase", 2): self = .passphrase(try PassphraseParameters(json: parts[1]))
        default: throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.identityOperation.recoveryKeyChoice")))
        }
    }

    /// Encodes the tagged form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .random: ["random"]
        case .passphrase(let parameters): ["passphrase", parameters.jsonValue()]
        }
    }

    /// What the key description records about the key's origin.
    var derivation: KeyDerivation {
        switch self {
        case .random: .random
        case .passphrase(let parameters): .passphrase(parameters.validated)
        }
    }
}

/// PBKDF2 parameters of a passphrase key, as its description records them.
package struct PassphraseParameters: Sendable, Equatable, JSONCodable {
    /// The validated parameters.
    let validated: FabricCrypto.SecretStoragePassphrase

    /// Wraps validated parameters.
    package init(_ validated: FabricCrypto.SecretStoragePassphrase) {
        self.validated = validated
    }

    /// Decodes `{salt, iterations, bits}`, refusing parameters outside FabricCrypto's bounds.
    package init(json: JSONView) throws(JSONDecodingError) {
        do {
            validated = try FabricCrypto.SecretStoragePassphrase(
                salt: try json.decode(String.self, at: "salt"), iterations: Int(clamping: try json.decode(Int64.self, at: "iterations")),
                bits: Int(clamping: try json.decode(Int64.self, at: "bits")))
        } catch {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.identityOperation.passphrase")))
        }
    }

    /// Encodes `{salt, iterations, bits}`.
    package func jsonValue() -> JSONValue {
        [
            "salt": .string(validated.salt), "iterations": .number(JSONNumber(Int64(validated.iterations))),
            "bits": .number(JSONNumber(Int64(validated.bits))),
        ]
    }
}

/// What `changeRecoveryKey` moves the held secrets to.
package enum RecoveryKeyChange: Sendable, Equatable, JSONCodable {
    /// A new default key made this way.
    case newKey(RecoveryKeyChoice)
    /// The current default key, which the user entered: the held secrets are re-encrypted under it and the
    /// pointer stays.
    case currentDefault

    /// Decodes `["newKey", choice]` or `["currentDefault"]`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let parts = try json.elements()
        switch (try parts.first?.string(), parts.count) {
        case ("newKey", 2): self = .newKey(try RecoveryKeyChoice(json: parts[1]))
        case ("currentDefault", 1): self = .currentDefault
        default: throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.identityOperation.recoveryKeyChange")))
        }
    }

    /// Encodes the tagged form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .newKey(let choice): ["newKey", choice.jsonValue()]
        case .currentDefault: ["currentDefault"]
        }
    }
}

/// Why `resetBackup` may replace a usable backup (EI 1.27, C73).
package enum BackupResetConsent: Sendable, Equatable, JSONCodable {
    /// No consent: the old version is restored in full first (`e2ee.backupRestore`, which needs the app).
    case restoreFirst
    /// The user accepted losing the keys only the old version holds; the count the sheet named.
    case acceptedLoss(keysAtRisk: Int64)

    /// Decodes `["restoreFirst"]` or `["acceptedLoss", count]`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let parts = try json.elements()
        switch (try parts.first?.string(), parts.count) {
        case ("restoreFirst", 1): self = .restoreFirst
        case ("acceptedLoss", 2): self = .acceptedLoss(keysAtRisk: try parts[1].int64())
        default: throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.identityOperation.consent")))
        }
    }

    /// Encodes the tagged form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .restoreFirst: ["restoreFirst"]
        case .acceptedLoss(let count): ["acceptedLoss", .number(JSONNumber(count))]
        }
    }
}

/// `identity_operation.kind` (EI 1.5): append-only codes.
enum IdentityOperationCode: Int64, PersistedCode, CaseIterable, Sendable {
    /// `bootstrapCrossSigning`.
    case bootstrapCrossSigning = 1
    /// `setupRecovery`.
    case setupRecovery = 2
    /// `changeRecoveryKey`.
    case changeRecoveryKey = 3
    /// `adoptIdentity`.
    case adoptIdentity = 4
    /// `enableBackup`.
    case enableBackup = 5
    /// `resetBackup`.
    case resetBackup = 6
    /// `resetIdentity`.
    case resetIdentity = 7
    /// `removeOtherCopies`.
    case removeOtherCopies = 8
    /// `disableBackup`.
    case disableBackup = 9
    /// `adoptBackupKey`.
    case adoptBackupKey = 10

    /// Whether the operation publishes cross-signing keys it generated, so its journal row means "generated
    /// keys not yet confirmed published" until its confirmation step (EI 1.26 `publicKeysNotPublished`).
    var publishesIdentity: Bool {
        switch self {
        case .bootstrapCrossSigning, .resetIdentity: true
        case .setupRecovery, .changeRecoveryKey, .adoptIdentity, .adoptBackupKey, .enableBackup, .disableBackup, .resetBackup, .removeOtherCopies:
            false
        }
    }
}

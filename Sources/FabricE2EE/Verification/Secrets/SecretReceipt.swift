package import FabricCore
internal import FabricCrypto
package import FabricJSON
package import FabricProtocol
package import FabricStore
package import FabricWork
internal import os

/// Accepts `m.secret.send` (EI 1.16, 1.24 step 2, C70): only over Olm, only from an own device this device
/// sent an outstanding request for that secret to, and only when the secret derives the published public key
/// (a cross-signing private key the published key of its role; the backup key the `auth_data.public_key` of
/// the current version). A valid secret is stored in `private_key` with source `secretShare`, its request is
/// fulfilled, the other devices asked are told to stop, and a flow waiting for secrets learns of it.
///
/// ```swift
/// let outcome = try receipt.accept(content, from: event.sender, channel: event.channel, in: &txn)
/// ```
package struct SecretReceipt: Sendable {
    /// This device.
    private let device: OwnDevice
    /// The request bookkeeping.
    private let requests: SecretRequests

    /// A receipt for `device`, sending cancellations through `creator`.
    package init(device: OwnDevice, creator: IntentCreator) {
        self.device = device
        requests = SecretRequests(device: device, creator: creator)
    }

    /// Validates and stores one received secret; returns what happened and, when stored, which secret.
    package func accept(_ content: JSONValue, from sender: UserId, channel: ToDeviceChannel, in txn: inout WriteTransaction)
        throws(StoreFailure) -> SecretReceiptOutcome
    {
        guard case .olm(.device(let answerer, _, _)) = channel, sender == device.user else {
            Log.verification.notice("m.secret.send not from a known own device over Olm; ignored")
            return .refused(.untrustedChannel)
        }
        guard let parsed = try? SecretSendContent(json: try JSONDocument.parse(content.encoded()).root) else {
            return .refused(.malformed)
        }
        guard case .found(let request) = try SecretRequests.outstanding(parsed.requestId, in: txn), request.targets.contains(answerer) else {
            Log.verification.notice("m.secret.send answering no outstanding request to that device; ignored")
            return .refused(.unsolicited)
        }
        guard let usage = request.name.privateKeyUsage else {
            return .refused(.unknownSecret)
        }
        let material: PrivateKeyMaterial
        do {
            material = try PrivateKeyMaterial(try ConstantTime.decodeBase64(parsed.secret))
        } catch {
            return .refused(.malformed)
        }
        if usage == .backupDecryption, case .neverRead = try BackupStateStore.current(in: txn).version {
            return try holdUntilVersionRead(material, request: request, answeredBy: answerer, in: &txn)
        }
        guard let publicKey = try SecretValidation.publicKey(of: material, for: usage, owner: device.user, in: txn) else {
            Log.verification.notice("a received secret does not derive the published key; refused")
            return .refused(.doesNotMatchPublishedKey)
        }
        try PrivateKeyStore.store(material, as: usage, publicKey: publicKey, source: .secretShare, in: &txn)
        try requests.fulfilled(request, answeredBy: answerer, in: &txn)
        Log.verification.info("secret received and stored: \(request.name.wireValue, privacy: .public)")
        return .stored(request.name)
    }
}

extension SecretReceipt {
    /// The backup key, shared before this store ever read the server's backup version (a new device verified before the
    /// acquisition's `e2ee.readBackupVersion` answered, EI 1.27): it cannot be checked against a version yet, and the
    /// device that sent it will not send it again, so it is held as this device's backup key with source `secretShare`.
    /// The version read judges it when it lands: a key that derives the version's public key makes the version
    /// `keyMatchesTrustedKey`, and the restore and uploads start; a key that does not opens nothing and the configuration
    /// verdict reports the mismatch with its repair (EI 1.26). Once a version is known or known to be absent, the key is
    /// checked at once as before.
    private func holdUntilVersionRead(
        _ material: PrivateKeyMaterial, request: OutstandingSecretRequest, answeredBy answerer: DeviceId, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> SecretReceiptOutcome {
        guard let derived = try? Curve25519PrivateKey(secret: material.secret).publicKey else {
            return .refused(.malformed)
        }
        try PrivateKeyStore.store(material, as: .backupDecryption, publicKey: derived.bytes, source: .secretShare, in: &txn)
        try requests.fulfilled(request, answeredBy: answerer, in: &txn)
        Log.verification.info("backup key received before the backup version was read; held until the read judges it")
        return .stored(request.name)
    }
}

/// What a received secret did.
package enum SecretReceiptOutcome: Sendable, Equatable {
    /// Validated and stored.
    case stored(SecretName)
    /// Refused, for this reason.
    case refused(SecretRefusal)
}

/// Why a received secret was refused.
package enum SecretRefusal: Sendable, Equatable {
    /// Not Olm-encrypted from a known own device.
    case untrustedChannel
    /// The content or the secret does not decode.
    case malformed
    /// No outstanding request for it was sent to that device.
    case unsolicited
    /// A secret Fabric does not use.
    case unknownSecret
    /// It does not derive the published public key.
    case doesNotMatchPublishedKey
}

/// Checks a private key against the key the account publishes for its role.
enum SecretValidation {
    /// The derived public key bytes when `material` derives the published key for `usage` of `owner`, else `nil`.
    static func publicKey<Source: TrustSource & ~Copyable>(
        of material: PrivateKeyMaterial, for usage: PrivateKeyUsage, owner: UserId, in source: borrowing Source
    ) throws(StoreFailure) -> [UInt8]? {
        switch usage {
        case .master, .selfSigning, .userSigning:
            guard case .interned(let nid) = try source.lookup(owner), let role = usage.crossSigningRole,
                case .found(let published) = try CrossSigningKeys.key(role, of: nid, in: source), published.validity == .valid,
                let derived = try? Ed25519PrivateKey(seed: material.secret).publicKey.bytes, derived == published.publicKey
            else {
                return nil
            }
            return derived
        case .backupDecryption:
            guard case .known(let authData) = try BackupAuthRead.current(in: source),
                let published = try? Curve25519PublicKey(base64: authData.publicKey),
                let derived = try? Curve25519PrivateKey(secret: material.secret).publicKey, derived == published
            else {
                return nil
            }
            return derived.bytes
        }
    }
}

/// The private-key row a secret is stored in.
extension SecretName {
    /// The usage of the secret, when Fabric uses it.
    var privateKeyUsage: PrivateKeyUsage? {
        switch self {
        case .crossSigningMaster: .master
        case .crossSigningSelfSigning: .selfSigning
        case .crossSigningUserSigning: .userSigning
        case .megolmBackupV1: .backupDecryption
        case .unknown: nil
        }
    }
}

/// The cross-signing role of a private key.
extension PrivateKeyUsage {
    /// The role, for the three cross-signing keys.
    var crossSigningRole: CrossSigningRole? {
        switch self {
        case .master: .master
        case .selfSigning: .selfSigning
        case .userSigning: .userSigning
        case .backupDecryption: nil
        }
    }

    /// The secret name the key is shared under.
    var secretName: SecretName {
        switch self {
        case .master: .crossSigningMaster
        case .selfSigning: .crossSigningSelfSigning
        case .userSigning: .crossSigningUserSigning
        case .backupDecryption: .megolmBackupV1
        }
    }
}

/// Reads the current backup version's auth data from `backup_state` (EI 1.27; the backup jobs write it).
enum BackupAuthRead {
    /// The auth data of the version last read, when one is known.
    static func current<Source: CryptoStateSource & ~Copyable>(in source: borrowing Source) throws(StoreFailure) -> BackupAuthKnowledge {
        guard let raw = try source.query(BackupAuthQuery.current, NoBindings()).first else {
            return .noVersion
        }
        guard let document = try? JSONDocument.parse(raw), let authData = try? BackupAuthData(json: document.root) else {
            throw .corruptRow(RowLocation(module: .e2ee, column: "backup_state.auth_data", defect: .outOfRange))
        }
        return .known(authData)
    }
}

/// Whether a backup version's auth data is known.
enum BackupAuthKnowledge: Sendable {
    /// Known.
    case known(BackupAuthData)
    /// No version is known.
    case noVersion
}

/// The auth data of a known version.
private enum BackupAuthQuery: StoreQuery {
    /// The current version.
    case current

    /// No parameters.
    typealias Bindings = NoBindings
    /// The raw auth data.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT auth_data FROM backup_state WHERE id = 1 AND read_state = 2" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

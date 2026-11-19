package import FabricCore
internal import FabricCrypto
package import FabricJSON
package import FabricProtocol
package import FabricStore
package import FabricWork
internal import os

/// Receives `m.secret.send` over Olm from the own device asked. A cross-signing key must derive the
/// published key for its role. A backup key also requires current device trust and a fresh version check.
///
/// ```swift
/// let outcome = try receipt.accept(content, from: event.sender, channel: event.channel, in: &txn)
/// ```
package struct SecretReceipt: Sendable {
    /// This device.
    private let device: OwnDevice
    /// The request bookkeeping.
    private let requests: SecretRequests

    /// Queues confirmation of a backup reply.
    private let creator: IntentCreator

    /// A receipt for `device`, sending cancellations through `creator`.
    package init(device: OwnDevice, creator: IntentCreator) {
        self.device = device
        self.creator = creator
        requests = SecretRequests(device: device, creator: creator)
    }

    /// Validates and stores one received secret; returns what happened and, when stored, which secret.
    package func accept(_ content: JSONValue, from sender: UserId, channel: ToDeviceChannel, in txn: inout WriteTransaction)
        throws(StoreFailure) -> SecretReceiptOutcome
    {
        guard case .olm(.device(let answerer, let curve, let ed)) = channel, sender == device.user else {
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
        if usage == .backupDecryption {
            let reply = BackupSecretReply(requestID: parsed.requestId, device: answerer, curve: curve.base64, ed: ed.base64, secret: parsed.secret)
            return try reply.queueCheck(own: device, creator: creator, in: &txn)
        }
        let material: PrivateKeyMaterial
        do {
            material = try PrivateKeyMaterial(try ConstantTime.decodeBase64(parsed.secret))
        } catch {
            return .refused(.malformed)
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

/// What a received secret did.
package enum SecretReceiptOutcome: Sendable, Equatable {
    /// Validated and stored.
    case stored(SecretName)
    /// A backup reply is awaiting a fresh version read.
    case checkingBackupVersion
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
            return nil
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

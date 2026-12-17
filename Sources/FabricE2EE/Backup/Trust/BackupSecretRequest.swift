internal import FabricCore
internal import FabricCrypto
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore
internal import FabricWork
internal import os

/// Binds the opaque request ID to the version, public key and store generation of one backup attempt.
struct BackupSecretRequest: Sendable, Equatable {
    /// The prefix shared by attempts for this backup.
    let scope: String

    /// The current backup, when the verified Mac still needs its key.
    static func needed<Source: ReadableTransaction & ~Copyable>(by own: OwnDevice, in source: borrowing Source)
        throws(StoreFailure) -> BackupSecretRequest?
    {
        let state = try BackupStateStore.current(in: source)
        guard state.preference != .disabled, state.trust != .notApplicable, let version = state.known,
            let publicKey = try? Curve25519PublicKey(base64: version.authData.publicKey),
            try OwnTrustedDevices.thisDevice(own, in: source) == .trusted,
            try BackupKeys.openingKey(for: version, in: source) == nil
        else {
            return nil
        }
        let fields: JSONValue = [version.version.rawValue.jsonValue(), publicKey.base64.jsonValue(), String(state.generation.value).jsonValue()]
        return BackupSecretRequest(scope: Base64.encode(SHA256Digest.hash(fields.encoded())) + ".")
    }

    /// Makes a fresh request ID, even on another attempt to the same device.
    func nextID() -> String {
        scope + TransactionId.generate().rawValue
    }

    /// Whether the request ID was made for this backup.
    func matches(_ id: String) -> Bool {
        id.hasPrefix(scope)
    }

    /// The currently trusted keys of a named own device, never the Mac's own.
    static func trustedTarget<Source: ReadableTransaction & ~Copyable>(_ target: DeviceId, own: OwnDevice, in source: borrowing Source)
        throws(StoreFailure) -> StoredDevice?
    {
        guard target != own.device, case .interned(let user) = try source.lookup(own.user),
            case .found(let device) = try DeviceStore.device(target, of: user, in: source),
            try OwnTrustedDevices.standing(of: device, owner: own, in: source) == .trusted
        else {
            return nil
        }
        return device
    }

    /// Checks a queued backup request again immediately before it leaves, including on network retries.
    static func canSend(_ message: PlaintextToDevice, own: OwnDevice, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> Bool
    {
        guard let content = try? SecretRequestContent(json: JSONDocument.parse(message.content.encoded()).root),
            content.name == .megolmBackupV1
        else {
            return true
        }
        guard message.user == own.user, case .device(let target) = message.target,
            case .found(let request) = try SecretRequests.outstanding(content.requestId, in: snapshot),
            request.name == .megolmBackupV1, request.targets == [target],
            try needed(by: own, in: snapshot)?.matches(content.requestId) == true
        else {
            return false
        }
        return try trustedTarget(target, own: own, in: snapshot) != nil
    }
}

/// One authenticated Olm reply. The work engine seals it in the version read's payload until that read answers.
struct BackupSecretReply: Sendable, Equatable, JSONCodable, CustomReflectable {
    /// The attempt answered.
    let requestID: String
    /// The device authenticated by Olm.
    let device: DeviceId
    /// The sender's Curve25519 public key from Olm.
    let curve: String
    /// The sender's Ed25519 public key from Olm.
    let ed: String
    /// The encoded private key. Never logged.
    let secret: String

    /// A reply that has passed Olm authentication.
    init(requestID: String, device: DeviceId, curve: String, ed: String, secret: String) {
        self.requestID = requestID
        self.device = device
        self.curve = curve
        self.ed = ed
        self.secret = secret
    }

    /// Decodes the sealed intent payload.
    init(json: JSONView) throws(JSONDecodingError) {
        requestID = try json.decode(String.self, at: "request")
        device = try json.decode(DeviceId.self, at: "device")
        curve = try json.decode(String.self, at: "curve")
        ed = try json.decode(String.self, at: "ed")
        secret = try json.decode(String.self, at: "secret")
    }

    /// Encodes the payload for sealing.
    func jsonValue() -> JSONValue {
        ["request": .string(requestID), "device": device.jsonValue(), "curve": .string(curve), "ed": .string(ed), "secret": .string(secret)]
    }

    /// Keep the reply's secret out of reflection and diagnostics.
    var customMirror: Mirror { Mirror(self, children: []) }

    /// Checks the request's lifetime, the Mac's standing and the answering device's current keys and trust.
    func outstanding(own: OwnDevice, in txn: borrowing WriteTransaction) throws(StoreFailure) -> OutstandingSecretRequest? {
        guard case .found(let request) = try SecretRequests.outstanding(requestID, in: txn),
            request.name == .megolmBackupV1, request.targets == [device],
            try BackupSecretRequest.needed(by: own, in: txn)?.matches(requestID) == true,
            let target = try BackupSecretRequest.trustedTarget(device, own: own, in: txn),
            target.curve25519.base64 == curve, target.ed25519.base64 == ed
        else {
            return nil
        }
        return request
    }

    /// Checks the reply where it arrives, then asks the server to confirm the version before adoption.
    func queueCheck(own: OwnDevice, creator: IntentCreator, in txn: inout WriteTransaction) throws(StoreFailure) -> SecretReceiptOutcome {
        guard try outstanding(own: own, in: txn) != nil else {
            Log.backup.notice("backup key reply outside a current trusted request; ignored")
            return .refused(.untrustedChannel)
        }
        guard let key = privateKey else {
            return .refused(.malformed)
        }
        guard let version = try BackupStateStore.current(in: txn).known, opens(version, with: key) else {
            // The peer may have learned of a replacement before this Mac. Check once for this attempt.
            try SecretRequests.retireBackupRequest(in: &txn)
            try BackupVersionReads(creator: creator).request(in: &txn)
            Log.backup.notice("backup key reply does not open the requested version; ignored")
            return .refused(.doesNotMatchPublishedKey)
        }
        _ = try creator.insert(
            NewIntent<ReadBackupVersionKind>(
                id: IntentID.random(), payload: ReadBackupVersionPayload(reply: self),
                key: IdempotencyKey(kind: ReadBackupVersionKind.id, naturalText: requestID),
                source: .internalWork, dependencies: [], trace: TraceID.random()), in: &txn)
        return .checkingBackupVersion
    }

    /// The key to assess, or nil for invalid material.
    var privateKey: BackupPrivateKey? {
        try? BackupPrivateKey(secret: ConstantTime.decodeBase64(secret))
    }

    /// Checks the public half without relying on padding or other textual differences.
    func opens(_ version: KnownBackupVersion, with key: BackupPrivateKey) -> Bool {
        (try? Curve25519PublicKey(base64: version.authData.publicKey)) == key.publicKey
    }
}

package import FabricCore
internal import FabricCrypto
package import FabricJSON
internal import FabricProtocol
internal import FabricStore

/// Builds the `POST /keys/signatures/upload` body of a flow's signatures (EI 1.24 step 1; spec "Cross-signing"):
/// the peer own device's key or this device's key signed with the self-signing key, the peer user's master key
/// signed with the user-signing key.
///
/// Every signed object is the stored object exactly as received (minus `signatures` and `unsigned`), so the
/// signature covers what the server holds (backbone 8.4), and it must still carry the key the flow fixed at its
/// start: a key that changed in between is never signed (C70). tuwunel checks the signatures over canonical JSON
/// (L1 oracle).
enum SignatureBuilder {
    /// The signed upload of `targets` for `flow`, or why it cannot be built.
    static func build(
        _ targets: [SignatureTarget], flow: FlowIdentity, own: OwnDevice, in txn: borrowing WriteTransaction
    ) throws(StoreFailure) -> Result<SignedUpload, SignatureBuildFailure> {
        var users: [UserId: JSONObject] = [:]
        var expected: [ExpectedSignature] = []
        for target in targets {
            switch try signed(target, flow: flow, own: own, in: txn) {
            case .failure(let failure):
                return .failure(failure)
            case .success(let piece):
                users[piece.user, default: JSONObject()][JSONKey(piece.keyName)] = piece.object
                expected.append(ExpectedSignature(user: piece.user, keyName: piece.keyName, signer: piece.signer, target: target))
            }
        }
        let body = JSONObject(members: users.sorted { $0.key.rawValue < $1.key.rawValue }.map { JSONObject.Member(key: JSONKey($0.key.rawValue), value: .object($0.value)) })
        return .success(SignedUpload(body: .object(body), expected: expected))
    }

    /// The signed upload of a verified pin held without a signature (EI 1.12): the pinned user's stored master key, which
    /// must still be the pinned one and still verified, signed with the held user-signing key the pin names. A key that
    /// changed, a pin no longer verified, or a user-signing key no longer held is not signed (the checklist starts a
    /// new upload for the key that is current then). Once the held key matches the pin, a key that still cannot sign
    /// (its stored material does not make a key) is `unsignable`: nothing but a new key changes it.
    static func buildHeld(_ pin: HeldPin, own: OwnDevice, in txn: borrowing WriteTransaction) throws(StoreFailure)
        -> Result<SignedUpload, SignatureBuildFailure>
    {
        guard case .interned(let nid) = try txn.lookup(pin.user), case .found(let stored) = try CrossSigningKeys.key(.master, of: nid, in: txn),
            stored.validity == .valid, stored.publicKey == pin.masterKey.bytes, case .found(let held) = try IdentityPins.pin(of: nid, in: txn),
            held.state == .verified, held.masterKey == pin.masterKey.bytes
        else {
            return .failure(.keyChanged)
        }
        guard case .found(let signing) = try PrivateKeyStore.key(.userSigning, in: txn), signing.publicKey == pin.signer.bytes else {
            return .failure(.keyNotHeld)
        }
        switch try sign(stored.signedJSON, keyName: pin.masterKey.base64, owner: pin.user, signer: own.user, with: .userSigning, in: txn) {
        case .failure(.keyNotHeld):
            return .failure(.unsignable)
        case .failure(let failure):
            return .failure(failure)
        case .success(let piece):
            let body = JSONObject(members: [
                JSONObject.Member(key: JSONKey(piece.user.rawValue), value: .object(JSONObject(members: [JSONObject.Member(key: JSONKey(piece.keyName), value: piece.object)])))
            ])
            return .success(
                SignedUpload(
                    body: .object(body), expected: [ExpectedSignature(user: piece.user, keyName: piece.keyName, signer: piece.signer, target: .peerMaster)]))
        }
    }

    /// One signed object.
    private static func signed(
        _ target: SignatureTarget, flow: FlowIdentity, own: OwnDevice, in txn: borrowing WriteTransaction
    ) throws(StoreFailure) -> Result<SignedPiece, SignatureBuildFailure> {
        switch target {
        case .peerDevice:
            guard let pinned = flow.pinned, case .interned(let nid) = try txn.lookup(own.user),
                case .found(let device) = try DeviceStore.device(pinned.device, of: nid, in: txn), device.ed25519 == pinned.deviceKey
            else {
                return .failure(.keyChanged)
            }
            return try sign(device.signedJSON, keyName: pinned.device.rawValue, owner: own.user, signer: own.user, with: .selfSigning, in: txn)
        case .ownDevice:
            guard case .found(let account) = try OlmAccountStore.account(in: txn) else {
                return .failure(.keyChanged)
            }
            return try sign(account.deviceKeys, keyName: own.device.rawValue, owner: own.user, signer: own.user, with: .selfSigning, in: txn)
        case .peerMaster:
            guard let master = flow.pinned?.masterKey, case .interned(let nid) = try txn.lookup(flow.peerUser),
                case .found(let stored) = try CrossSigningKeys.key(.master, of: nid, in: txn), stored.validity == .valid,
                stored.publicKey == master.bytes
            else {
                return .failure(.keyChanged)
            }
            return try sign(stored.signedJSON, keyName: master.base64, owner: flow.peerUser, signer: own.user, with: .userSigning, in: txn)
        }
    }

    /// Signs the object of `owner` stored as `bytes` with `signer`'s held key of `usage`; the signature is filed
    /// under `signer`, whose key made it.
    private static func sign(
        _ bytes: [UInt8], keyName: String, owner: UserId, signer signingUser: UserId, with usage: PrivateKeyUsage,
        in txn: borrowing WriteTransaction
    ) throws(StoreFailure) -> Result<SignedPiece, SignatureBuildFailure> {
        guard case .found(let held) = try PrivateKeyStore.key(usage, in: txn), let key = try? Ed25519PrivateKey(seed: held.material.secret)
        else {
            return .failure(.keyNotHeld)
        }
        guard let document = try? JSONDocument.parse(bytes), case .object(var object) = try? document.root.value(),
            let covered = try? SignedPayload.canonicalBytes(received: document.root.raw, built: .null), let signature = try? key.sign(covered)
        else {
            return .failure(.unsignable)
        }
        let signer = "ed25519:\(key.publicKey.base64)"
        object["unsigned"] = nil
        object["signatures"] = .object(
            JSONObject(members: [
                JSONObject.Member(
                    key: JSONKey(signingUser.rawValue),
                    value: .object(JSONObject(members: [JSONObject.Member(key: JSONKey(signer), value: .string(signature.base64))])))
            ]))
        return .success(SignedPiece(user: owner, keyName: keyName, signer: signer, object: .object(object)))
    }
}

/// A signed upload: the request body and the signatures a read-back must find.
package struct SignedUpload: Sendable, Equatable {
    /// `{user: {key name: signed object}}`.
    package let body: JSONValue
    /// The signatures to find in `/keys/query`.
    package let expected: [ExpectedSignature]

    /// An upload from its parts.
    package init(body: JSONValue, expected: [ExpectedSignature]) {
        self.body = body
        self.expected = expected
    }
}

/// One signature a read-back must find.
package struct ExpectedSignature: Sendable, Equatable {
    /// The owner of the signed key.
    package let user: UserId
    /// The signed key's name in the upload: a device ID or a master key's Base64.
    package let keyName: String
    /// The signing key ID (`ed25519:<public key>`).
    package let signer: String
    /// Which flow signature it is.
    package let target: SignatureTarget

    /// An expectation from its parts.
    package init(user: UserId, keyName: String, signer: String, target: SignatureTarget) {
        self.user = user
        self.keyName = keyName
        self.signer = signer
        self.target = target
    }
}

/// One signed object of an upload.
private struct SignedPiece: Sendable {
    /// The owner of the signed key.
    let user: UserId
    /// The key's name in the upload.
    let keyName: String
    /// The signing key ID.
    let signer: String
    /// The signed object.
    let object: JSONValue
}

/// Why a signature could not be built.
package enum SignatureBuildFailure: Error, Sendable, Equatable {
    /// The signing private key is not held (or no longer matches).
    case keyNotHeld
    /// The key to sign changed since the flow fixed it, or is no longer stored.
    case keyChanged
    /// The stored object has no canonical form.
    case unsignable
}

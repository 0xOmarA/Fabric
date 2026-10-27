package import FabricCore
package import FabricCrypto
internal import FabricJSON
internal import FabricProtocol
package import FabricStore
package import FabricWork

/// The verifications this account made without signing them, and their signing (EI 1.12 `heldVerificationsSigned`,
/// 1.23, 1.24 step 1; PLAN W12.5).
///
/// A verification completed on a device that does not hold the user-signing key pins the peer's master key `verified`
/// locally without a signature (a member device before it holds the key, a guest always); `e2ee.salvageRetired` copies
/// verified pins from the user's retired stores; and an identity reset brings a new user-signing key that signed
/// nothing yet. Each leaves a `verified` pin of another user whose master key carries no valid signature of the account's
/// current user-signing key. This type reads which pins those are, in a reader snapshot or the owner's transaction,
/// starts one `e2ee.uploadSignatures` with a held-pin payload for each, and records a signature the server refused
/// (`held_signature_refusal`), so a pin is attempted once per pair of keys: its master key and our user-signing key.
///
/// A pin counts as handled when its stored master key (the object `/keys/query` returned, with its signatures) carries a
/// valid signature by the current user-signing key, or when a refusal is recorded for its current master key under that
/// key. A pin in `verifiedThenChanged` is never signed (a changed key is not the key that was verified), and the own
/// user's pin is the self-verification's, not this item's.
///
/// ```swift
/// switch try HeldVerifications.standing(of: own, in: txn) {
/// case .signed: markDone()
/// case .keyNotHeld: waitForTheKey()
/// case .unsigned(let pins): _ = try HeldVerifications(own: own, creator: creator).startSigning(pins, in: &txn)
/// }
/// ```
package struct HeldVerifications: Sendable {
    /// This device.
    private let own: OwnDevice
    /// Creates the upload intents.
    private let creator: IntentCreator

    /// Signing for `own`'s account, creating intents through `creator`, whose registry holds `UploadSignaturesKind`.
    package init(own: OwnDevice, creator: IntentCreator) {
        self.own = own
        self.creator = creator
    }

    /// Where the account's verified pins stand against its current user-signing key.
    package static func standing<Source: TrustSource & ~Copyable>(of own: OwnDevice, in source: borrowing Source)
        throws(StoreFailure) -> HeldSigningStanding
    {
        guard case .interned(let ownNid) = try source.lookup(own.user), case .found(let published) = try CrossSigningKeys.key(.userSigning, of: ownNid, in: source),
            published.validity == .valid, let signer = try? Ed25519PublicKey(validating: published.publicKey)
        else {
            return .keyNotHeld
        }
        guard case .found(let held) = try PrivateKeyStore.key(.userSigning, in: source), held.publicKey == published.publicKey else {
            return .keyNotHeld
        }
        var unsigned: [HeldPin] = []
        for row in try source.query(VerifiedPinQuery.all, NoBindings()) where row.user != ownNid {
            guard case .found(let stored) = try CrossSigningKeys.key(.master, of: row.user, in: source), stored.validity == .valid,
                stored.publicKey == row.masterKey, let master = try? Ed25519PublicKey(validating: row.masterKey),
                case .interned(let user) = try source.identifier(of: row.user)
            else {
                continue
            }
            if Self.isSigned(stored.signedJSON, by: signer, of: own.user) {
                continue
            }
            if try source.query(RefusalQuery.exists, Parameters(row.user, row.masterKey, signer.bytes)).first == 1 {
                continue
            }
            unsigned.append(HeldPin(user: user, masterKey: master, signer: signer))
        }
        return unsigned.isEmpty ? .signed : .unsigned(unsigned)
    }

    /// Starts (or finds) one upload for each of `pins`; returns the first one's intent, which the checklist records.
    package func startSigning(_ pins: [HeldPin], in txn: inout WriteTransaction) throws(StoreFailure) -> IntentID? {
        var first: IntentID?
        for pin in pins {
            let natural = "pin|\(pin.user.rawValue)|\(pin.masterKey.base64)|\(pin.signer.base64)"
            let insertion = try creator.insert(
                NewIntent<UploadSignaturesKind>(
                    id: IntentID.random(), payload: UploadSignaturesPayload(subject: .heldPin(pin), stage: .planned, misses: 0),
                    key: IdempotencyKey(kind: UploadSignaturesKind.id, naturalText: natural), source: .internalWork, dependencies: [],
                    trace: TraceID.random()),
                in: &txn)
            switch insertion {
            case .inserted(let id), .alreadyLive(let id), .alreadyPresent(let id): first = first ?? id
            }
        }
        return first
    }

    /// Records that the server refused (or never showed) `pin`'s signature by `signer`: the pin counts as handled until
    /// its master key or our user-signing key changes. Marks `trust` at the user, so the readiness loop re-reads.
    package static func recordRefusal(_ pin: HeldPin, in txn: inout WriteTransaction) throws(StoreFailure) {
        let nid = try txn.intern(pin.user)
        try txn.execute(
            RefusalInsert.insert, Parameters(nid, pin.masterKey.bytes, pin.signer.bytes), effect: .changes([.trust: [.user(pin.user)]]))
    }

    /// Whether the master key object `bytes` carries a valid signature of `owner`'s key `signer`.
    private static func isSigned(_ bytes: [UInt8], by signer: Ed25519PublicKey, of owner: UserId) -> Bool {
        guard let object = try? CrossSigningKeyObject(json: try JSONDocument.parse(bytes).root),
            let text = object.signatures?.signature(by: owner, key: KeyID(algorithm: .ed25519, identifier: signer.base64)),
            let signature = try? Ed25519Signature(base64: text), let covered = try? object.signedBytes(),
            case .valid = signer.verifies(signature, over: covered)
        else {
            return false
        }
        return true
    }
}

/// Where the account's verified pins stand.
package enum HeldSigningStanding: Sendable, Equatable {
    /// Every verified pin of another user is signed by the current user-signing key or its refusal is recorded.
    case signed
    /// This device does not hold the account's current user-signing key (or none is published): nothing can be signed
    /// until it arrives with this device's verification or the recovery key.
    case keyNotHeld
    /// These pins wait for their signature.
    case unsigned([HeldPin])
}

/// One verified pin to sign: the user, the master key the pin holds, and the user-signing key that signs it.
package struct HeldPin: Sendable, Hashable {
    /// The pinned user.
    package let user: UserId
    /// The pinned (and stored) master key.
    package let masterKey: Ed25519PublicKey
    /// Our user-signing public key the signature is made with.
    package let signer: Ed25519PublicKey

    /// A pin from its parts.
    package init(user: UserId, masterKey: Ed25519PublicKey, signer: Ed25519PublicKey) {
        self.user = user
        self.masterKey = masterKey
        self.signer = signer
    }

    /// `{"user", "master", "signer"}`, keys in unpadded Base64.
    var jsonValue: JSONValue {
        ["user": user.jsonValue(), "master": .string(masterKey.base64), "signer": .string(signer.base64)]
    }

    /// Decodes the JSON form.
    init(json: JSONView) throws(JSONDecodingError) {
        user = try json.decode(UserId.self, at: "user")
        guard let master = try? Ed25519PublicKey(base64: try json.decode(String.self, at: "master")),
            let signer = try? Ed25519PublicKey(base64: try json.decode(String.self, at: "signer"))
        else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.uploadSignatures.pin")))
        }
        masterKey = master
        self.signer = signer
    }
}

/// One verified pin as stored.
private struct VerifiedPinRow: SQLRowDecodable, Sendable {
    /// The pinned user.
    let user: UserNid
    /// The pinned master key.
    let masterKey: [UInt8]

    /// Decodes `user_nid, master_key`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        user = try row.userNid(0)
        masterKey = try row.blob(1)
    }
}

/// Every `verified` pin.
private enum VerifiedPinQuery: StoreQuery {
    /// In user order.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One pin.
    typealias Row = VerifiedPinRow

    /// The SQL (state 2 is `PinState.verified`).
    var sql: StaticString { "SELECT user_nid, master_key FROM identity_pin WHERE state = 2 ORDER BY user_nid" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Whether a refusal is recorded for a pin under a signer.
private enum RefusalQuery: StoreQuery {
    /// 1 when one is, 0 otherwise.
    case exists

    /// User, master key, signer key.
    typealias Bindings = Parameters<UserNid, [UInt8], [UInt8]>
    /// The flag.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        "SELECT EXISTS (SELECT 1 FROM held_signature_refusal WHERE user_nid = ? AND master_key = ? AND signer_key = ?)"
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Records a refusal.
private enum RefusalInsert: StoreStatement {
    /// Once per pin and signer.
    case insert

    /// User, master key, signer key.
    typealias Bindings = Parameters<UserNid, [UInt8], [UInt8]>

    /// The SQL.
    var sql: StaticString { "INSERT OR IGNORE INTO held_signature_refusal (user_nid, master_key, signer_key) VALUES (?, ?, ?)" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

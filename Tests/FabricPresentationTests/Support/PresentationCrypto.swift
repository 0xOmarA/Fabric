import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricRuntime
import FabricStore
import FabricSync
import FabricWork
import Foundation

/// EI's decryption over a presentation store, with the production sources the owner wires (`OwnerAssembly`): DC's
/// stored encrypted events, history-visibility membership, the ledger's relevance and no key backup. Sessions and events
/// are made with Fabric's own Megolm and delivered as a key-sharing channel delivers them; the interop suite checks the
/// cryptography against vodozemac, these tests check what the timeline makes of the stored results.
struct PresentationCrypto: Sendable {
    /// The store.
    let store: PresentationStore
    /// EI's ingest.
    let ingest: CryptoIngest

    /// The crypto of `store`'s account on `PresentationStore.own`.
    init(store: PresentationStore) {
        self.store = store
        ingest = CryptoIngest(
            device: PresentationStore.own, creator: IntentCreator(kinds: IntentKindRegistry()),
            sources: DecryptionSources(
                events: StoredEncryptedEvents(), membership: HistoryVisibilityMembership(account: PresentationStore.me), relevance: LedgerRelevance(),
                backup: NoKeyBackup()))
    }

    /// An `m.room.encrypted` event of `room` whose payload is `type` with `content` (JSON text), encrypted with `session`
    /// (which moves on), with `relatesTo` (JSON text) as its cleartext `m.relates_to`.
    static func encrypted(
        _ id: String, in room: RoomId, from sender: UserId, type: String, content: String, relatesTo: String? = nil,
        session: inout MegolmOutboundState, at timestamp: Int64
    ) throws -> TestMessage {
        let payload = #"{"type":"\#(type)","content":\#(content),"room_id":"\#(room.rawValue)"}"#
        let encryption = try Megolm.encrypt(session, Array(payload.utf8))
        session = encryption.successor
        let relation = try relatesTo.map { try RelatesToContent(json: try JSONDocument.parse(Array($0.utf8)).root) }
        let envelope = EncryptedEventContent(
            payload: .megolm(MegolmCiphertext(ciphertext: encryption.message.base64, sessionId: try FabricCore.MegolmSessionId(session.sessionId.value))),
            relatesTo: relation)
        return TestMessage(
            id, in: room, from: sender, type: "m.room.encrypted", extra: "", content: String(decoding: envelope.jsonValue().encoded(), as: UTF8.self),
            at: timestamp)
    }

    /// Delivers the inbound copy of `session` from index 0 for `room`, created by `creator`, with `provenance`.
    func deliver(_ session: MegolmOutboundState, room: RoomId, creator: SessionCreator, provenance: SessionProvenance) async throws {
        let state = try Megolm.inbound(importing: try Megolm.export(Megolm.inbound(fromOutbound: session), at: MessageIndex(0)))
        let decryption = ingest.decryption
        try await store.write { txn throws(StoreFailure) in
            let sender = InboundSender(curve: creator.curve, user: try txn.intern(creator.user), claimedEd25519: creator.ed25519)
            _ = try decryption.deliver(
                [InboundCopy(state: state, room: try txn.intern(room), sender: sender, provenance: provenance, sharedHistory: .notShared)], in: &txn)
        }
    }

    /// Decrypts the stored encrypted events `messages` of `room` as DC's step 5 does, in one write.
    func decrypt(_ messages: [TestMessage], in room: RoomId) async throws {
        let ingest = ingest
        let pending = try messages.map { message in
            PendingDecryption(
                id: try EventId(message.id), sender: message.sender, timestamp: ServerInstant(milliseconds: message.timestamp),
                content: try EncryptedEventContent(json: try JSONDocument.parse(Array(message.content.utf8)).root))
        }
        try await store.write { txn throws(StoreFailure) in
            var refs: [EncryptedEventRef] = []
            for event in pending {
                guard case .interned(let reference) = try txn.lookup(event.id) else {
                    throw .constraint(ConstraintName(kind: .storeInvariant, detail: "an encrypted test event is not stored"))
                }
                refs.append(
                    EncryptedEventRef(nid: reference.nid, id: event.id, sender: event.sender, originServerTimestamp: event.timestamp, content: event.content))
            }
            _ = try ingest.decryptRoomEvents(refs, room: room, prepared: .none, in: &txn)
        }
    }
}

/// An encrypted event about to be decrypted.
private struct PendingDecryption: Sendable {
    /// Its ID.
    let id: EventId
    /// Its sender.
    let sender: UserId
    /// `origin_server_ts`.
    let timestamp: ServerInstant
    /// Its encrypted content.
    let content: EncryptedEventContent
}

/// A session's creating device: owner, keys and the secrets that sign its device keys.
struct SessionCreator: Sendable {
    /// The owner.
    let user: UserId
    /// The device.
    let device: DeviceId
    /// The device's Olm secrets.
    let secrets: OlmAccountSecrets

    /// The identity key.
    var curve: Curve25519PublicKey {
        secrets.identityKey.publicKey
    }

    /// The signing key.
    var ed25519: Ed25519PublicKey {
        secrets.signingKey.publicKey
    }

    /// A session delivered over Olm by this device, before its device keys are stored.
    var direct: SessionProvenance {
        .direct(.pendingDevice(curve25519: curve, claimedEd25519: ed25519))
    }

    /// A device `device` of `user` with fresh keys.
    static func of(_ user: UserId, device: String) throws -> SessionCreator {
        SessionCreator(user: user, device: try DeviceId(device), secrets: try OlmAccountSecrets.generate())
    }
}

/// A user's cross-signing identity, built and signed here and stored as a `/keys/query` answer would store it.
struct CrossSigningIdentity: Sendable {
    /// The user.
    let user: UserId
    /// The master key.
    let master: Ed25519PrivateKey
    /// The self-signing key.
    let selfSigning: Ed25519PrivateKey

    /// A new identity of `user`.
    static func create(for user: UserId) throws -> CrossSigningIdentity {
        CrossSigningIdentity(user: user, master: try Ed25519PrivateKey.generate(), selfSigning: try Ed25519PrivateKey.generate())
    }

    /// The self-signed `device_keys` of `creator`'s device, also signed by the self-signing key when `crossSigned`.
    func deviceKeys(of creator: SessionCreator, crossSigned: Bool) throws -> DeviceKeysObject {
        let own = OwnDevice(user: user, device: creator.device, account: try AccountKey("00000000000000000000000000000000"))
        let signed = try KeySigning.deviceKeys(of: creator.secrets, for: own)
        let object = try DeviceKeysObject(json: try JSONDocument.parse(signed.encoded()).root)
        guard crossSigned, case .object(var value) = signed, case .object(var signatures)? = value["signatures"],
            case .object(var mine)? = signatures[JSONKey(user.rawValue)]
        else {
            return object
        }
        mine[JSONKey("ed25519:\(selfSigning.publicKey.base64)")] = .string(try selfSigning.sign(try object.signedBytes()).base64)
        signatures[JSONKey(user.rawValue)] = .object(mine)
        value["signatures"] = .object(signatures)
        return try DeviceKeysObject(json: try JSONDocument.parse(JSONValue.object(value).encoded()).root)
    }

    /// Stores the identity's keys and `devices`, and pins the master key as a first sight does.
    func install(_ devices: [DeviceKeysObject], in txn: inout WriteTransaction) throws(StoreFailure) {
        let nid = try txn.intern(user)
        guard let master = try? masterObject(), let selfSigning = try? selfSigningObject() else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "cross-signing objects"))
        }
        try CrossSigningKeys.store(ListedCrossSigningKeys(master: master, selfSigning: selfSigning, userSigning: nil), of: user, nid: nid, in: &txn)
        for object in devices {
            guard case .success(let valid) = DeviceKeysValidation.validate(object, listedAs: user, device: object.deviceId) else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "device refused"))
            }
            _ = try DeviceStore.upsertListed(valid, user: nid, in: &txn)
        }
        try IdentityPins.observe(user, nid: nid, in: &txn)
    }

    /// Marks the identity verified, as a completed verification does.
    func verify(in txn: inout WriteTransaction) throws(StoreFailure) {
        try IdentityPins.markVerified(user, master: master.publicKey, in: &txn)
    }

    /// The master key object.
    private func masterObject() throws -> CrossSigningKeyObject {
        let key = master.publicKey.base64
        let value: JSONValue = ["user_id": user.jsonValue(), "usage": ["master"], "keys": [JSONKey("ed25519:\(key)"): .string(key)]]
        return try CrossSigningKeyObject(json: try JSONDocument.parse(value.encoded()).root)
    }

    /// The self-signing key object, signed by the master key.
    private func selfSigningObject() throws -> CrossSigningKeyObject {
        let key = selfSigning.publicKey.base64
        let unsigned: JSONValue = ["user_id": user.jsonValue(), "usage": ["self_signing"], "keys": [JSONKey("ed25519:\(key)"): .string(key)]]
        let covered = try CrossSigningKeyObject(json: try JSONDocument.parse(unsigned.encoded()).root).signedBytes()
        let signed: JSONValue = [
            "user_id": user.jsonValue(), "usage": ["self_signing"], "keys": [JSONKey("ed25519:\(key)"): .string(key)],
            "signatures": [JSONKey(user.rawValue): [JSONKey("ed25519:\(master.publicKey.base64)"): .string(try master.sign(covered).base64)]],
        ]
        return try CrossSigningKeyObject(json: try JSONDocument.parse(signed.encoded()).root)
    }
}

import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricStore
@testable import FabricSync
import FabricWork

/// A sender's Megolm session in a harness's store: delivered from a device whose list the store does not hold, so EI's
/// trust graph reads every message it decrypts as `notCrossSigned` (owner decision 16, answer 5), the session a message
/// from an unverified device decrypts with; or from a device the store lists cross-signed (`crossSignedDevice`).
struct SealedSender {
    /// The sender's outbound session, at its first index.
    let session: MegolmOutboundState
    /// The sender's room.
    let room: RoomId

    /// Delivers a new session of `sender` in `room` to `harness`'s store, as a room key from a device not yet listed
    /// delivers it.
    static func pendingDevice(of sender: UserId, in room: RoomId, harness: SendHarness) async throws -> SealedSender {
        let secrets = try OlmAccountSecrets.generate()
        let curve = secrets.identityKey.publicKey
        let signing = secrets.signingKey.publicKey
        return try await deliver(
            of: sender, in: room, from: .pendingDevice(curve25519: curve, claimedEd25519: signing), curve: curve, signing: signing, harness: harness)
    }

    /// Delivers a new session of `sender` in `room` to `harness`'s store, received directly from the device `evidence`
    /// names, whose identity key is `curve` and signing key `signing`.
    static func deliver(
        of sender: UserId, in room: RoomId, from evidence: SenderEvidence, curve: Curve25519PublicKey, signing: Ed25519PublicKey, harness: SendHarness
    ) async throws -> SealedSender {
        let session = try Megolm.newOutbound()
        let state = try Megolm.inbound(importing: try Megolm.export(Megolm.inbound(fromOutbound: session), at: MessageIndex(0)))
        let decryption = decryption(of: harness)
        try await harness.write { txn throws(StoreFailure) in
            let inbound = InboundSender(curve: curve, user: try txn.intern(sender), claimedEd25519: signing)
            let copy = InboundCopy(state: state, room: try txn.intern(room), sender: inbound, provenance: .direct(evidence), sharedHistory: .notShared)
            _ = try decryption.deliver([copy], in: &txn)
        }
        return SealedSender(session: session, room: room)
    }

    /// The `m.room.encrypted` event `id` from `sender` whose payload is a text message `body`, encrypted with the session
    /// at its first index.
    func message(_ id: String, body: String, from sender: UserId) throws -> UnreadEvent {
        let payload: JSONValue = ["type": "m.room.message", "content": ["msgtype": "m.text", "body": .string(body)], "room_id": room.jsonValue()]
        let encryption = try Megolm.encrypt(session, payload.encoded())
        let sessionId = try FabricCore.MegolmSessionId(session.sessionId.value)
        let content = #"{"algorithm":"m.megolm.v1.aes-sha2","ciphertext":"\#(encryption.message.base64)","session_id":"\#(sessionId.rawValue)"}"#
        return UnreadEvent(id: try EventId(id), sender: sender, type: "m.room.encrypted", stateKey: nil, content: content)
    }

    /// Decrypts the stored encrypted events `events` of the room, as the commit that stores them does.
    func decrypt(_ events: [EventId], harness: SendHarness) async throws {
        let room = room
        try await harness.write { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                try decrypt(events, harness: harness, in: &txn)
            }
        }
    }

    /// Decrypts the stored encrypted events `events` of the room in `txn`, the room's isolated transaction that placed
    /// them, so the projections its commit runs read their decryption.
    func decrypt(_ events: [EventId], harness: SendHarness, in txn: inout WriteTransaction) throws(StoreFailure) {
        var nids: [EventNid] = []
        for event in events {
            if case .interned(let reference) = try txn.lookup(event) {
                nids.append(reference.nid)
            }
        }
        let refs = try StoredEncryptedEvents().encryptedEvents(nids, in: txn).map(\.event)
        _ = try Self.decryption(of: harness).decryptRoomEvents(refs, room: room, prepared: .none, in: &txn)
    }

    /// EI's decryption for the harness's device, which creates no intent.
    private static func decryption(of harness: SendHarness) -> DecryptionService {
        let own = OwnDevice(user: SendHarness.me, device: try! DeviceId("SENDDEVICE"), account: harness.schema.store.account)
        return DecryptionService(device: own, creator: IntentCreator(kinds: IntentKindRegistry()), sources: .detached)
    }
}

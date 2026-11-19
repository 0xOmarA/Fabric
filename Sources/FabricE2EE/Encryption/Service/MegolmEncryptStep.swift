internal import FabricCore
internal import FabricCrypto
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore
internal import os

/// The Megolm half of a send (EI 1.17, 1.19, E2): encrypts one committed plaintext with exactly the prepared
/// session and stores the ratchet's successor and the advanced custody watermark in the caller's transaction.
///
/// The plaintext payload is `{"type", "content", "room_id"}` (the room ID inside keeps the server from moving the
/// message to another room); the `m.room.encrypted` content carries the algorithm, this device's identity key
/// and device ID (deprecated, still sent as the spec asks), the session ID, the ciphertext, and a cleartext copy
/// of the content's `m.relates_to` so the server can aggregate relations (S7). The message that reaches the
/// room's message limit marks the session retiring in the same transaction, which is the transaction that
/// observes that trigger (EI 1.19): later sends prepare a new session.
///
/// Before encrypting, the step observes the triggers no other transaction marks (the period on the homeserver
/// clock, the `shared_history` boundary, a device that may hold the key and no longer qualifies) through
/// `PreparedSessionCheck`; one that holds marks the row retiring in this transaction and the send is refused
/// with `sessionReplaced`, exactly as if an earlier transaction had marked it.
///
/// ```swift
/// let encrypted = try MegolmEncryptStep(context: context).encrypt(room: room, purpose: .roomEvent, content: content, prepared: ref, in: &txn)
/// ```
struct MegolmEncryptStep {
    /// This device, the room facts, the policy and the homeserver clock the triggers read.
    let context: EncryptionContext

    /// Encrypts `content` for `room` with the session `prepared` names.
    func encrypt(
        room: RoomId, purpose: SendPurpose, content: OutgoingContent, prepared: OutboundSessionRef, in txn: inout WriteTransaction
    ) throws(EncryptFailure) -> EncryptedContent {
        guard case .interned(let nid) = try store({ () throws(StoreFailure) in try txn.lookup(room) }),
            case .found(let stored) = try store({ () throws(StoreFailure) in try OutboundMegolmStore.session(for: nid, in: txn) }),
            try store({ () throws(StoreFailure) in try SessionText.of(stored.sessionId) }) == prepared.sessionId,
            stored.retirement == .active
        else {
            Log.crypto.notice("encrypt found its prepared session replaced or retiring; the send prepares again")
            throw .sessionReplaced
        }
        switch try store({ () throws(StoreFailure) in
            try PreparedSessionCheck(context: context).standing(of: stored, room: room, purpose: purpose, in: &txn)
        }) {
        case .usable:
            break
        case .retire(let trigger):
            try store { () throws(StoreFailure) in try OutboundMegolmStore.markRetiring(room: nid, in: &txn) }
            Log.crypto.notice("encrypt observed a rotation trigger, marked the session retiring: \(trigger.name, privacy: .public)")
            throw .sessionReplaced
        case .homeserverTimeUnknown:
            Log.crypto.notice("encrypt cannot check the session's period without the homeserver's time; the send prepares again")
            throw .sessionReplaced
        }
        guard case .found(let account) = try store({ () throws(StoreFailure) in try OlmAccountStore.account(in: txn) }) else {
            throw .store(.constraint(ConstraintName(kind: .storeInvariant, detail: "e2ee.olm_account has no row; nothing can be encrypted")))
        }
        let payload: JSONValue = [
            "type": content.eventType.jsonValue(), "content": .object(content.content), "room_id": room.jsonValue(),
        ]
        let encryption: MegolmEncryption
        do {
            encryption = try Megolm.encrypt(stored.state, payload.encoded())
        } catch {
            throw .store(.constraint(ConstraintName(kind: .storeInvariant, detail: "e2ee.megolm encryption failed")))
        }
        let watermark = try store { () throws(StoreFailure) in
            let watermark = try OutboundMegolmStore.storeEncrypted(encryption.successor, room: nid, in: &txn)
            if stored.messages + 1 >= stored.rotation.messageLimit {
                try OutboundMegolmStore.markRetiring(room: nid, in: &txn)
            }
            return watermark
        }
        var wire = JSONObject(members: [
            JSONObject.Member(key: "algorithm", value: .string(EncryptionAlgorithm.megolmV1.wireValue)),
            JSONObject.Member(key: "sender_key", value: .string(account.secrets.identityKey.publicKey.base64)),
            JSONObject.Member(key: "device_id", value: context.device.device.jsonValue()),
            JSONObject.Member(key: "session_id", value: prepared.sessionId.jsonValue()),
            JSONObject.Member(key: "ciphertext", value: .string(encryption.message.base64)),
        ])
        if let relation = content.content["m.relates_to"] {
            wire["m.relates_to"] = relation
        }
        Log.crypto.debug("encrypted a \(Self.name(of: purpose), privacy: .public) event at index \(encryption.index.value, privacy: .public)")
        return EncryptedContent(
            eventType: try store { () throws(StoreFailure) in try ShareIntents.eventType("m.room.encrypted") }, content: .object(wire),
            session: prepared, index: encryption.index.value, watermark: watermark)
    }

    /// The purpose's name for the log.
    private static func name(of purpose: SendPurpose) -> String {
        switch purpose {
        case .roomEvent: "room"
        case .verification: "verification"
        }
    }

    /// Runs a store step, its failure as `EncryptFailure.store`.
    private func store<Value>(_ body: () throws(StoreFailure) -> Value) throws(EncryptFailure) -> Value {
        do {
            return try body()
        } catch {
            throw .store(error)
        }
    }
}

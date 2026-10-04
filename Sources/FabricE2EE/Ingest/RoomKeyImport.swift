internal import FabricCore
internal import FabricCrypto
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore
internal import os

/// Stores an `m.room_key` received over Olm (EI 1.16 routing table, 1.21).
///
/// A new session is inserted with provenance `direct` and the sender evidence of its channel. A known session
/// is improved only by a copy of the same room and the same creating device that starts at a lower index;
/// any other copy changes nothing. The full merge and provenance rules (forwarded and backup copies, the
/// waiting lookup and re-decryption) belong to the decryption service and extend this.
///
/// ```swift
/// switch try RoomKeyImport.importDirect(content, from: sender, evidence: evidence, in: &txn) { ... }
/// ```
enum RoomKeyImport {
    /// Imports the room key in `content`, sent by `sender` over the channel `evidence` describes.
    static func importDirect(
        _ content: JSONValue, from sender: UserId, evidence: SenderEvidence, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> RoomKeyOutcome {
        guard let document = try? JSONDocument.parse(content.encoded()), let key = try? RoomKeyContent(json: document.root),
            case .megolmV1 = key.algorithm
        else {
            return .refused
        }
        let state: MegolmInboundState
        do {
            state = try Megolm.inbound(from: try MegolmSessionKey(base64: key.sessionKey))
        } catch {
            return .refused
        }
        guard state.sessionId.value == key.sessionId.rawValue else {
            return .refused
        }
        let room = try txn.intern(key.roomId)
        let user = try txn.intern(sender)
        switch try InboundMegolmStore.session(state.sessionId, in: txn) {
        case .confirmedAbsent:
            _ = try InboundMegolmStore.insert(
                NewInboundSession(
                    state: state, room: room,
                    sender: InboundSender(curve: evidence.curve25519, user: user, claimedEd25519: evidence.ed25519),
                    provenance: StoredProvenance(kind: .direct, payload: ProvenancePayload(bytes: evidence.jsonValue().encoded())),
                    sharedHistory: key.sharedHistory == true ? .shared : .notShared),
                in: &txn)
            return .stored
        case .found(let stored):
            guard stored.room == room, stored.sender.curve == evidence.curve25519, stored.sender.user == user else {
                Log.crypto.notice("room key for a known session from another room or device refused")
                return .refused
            }
            guard state.firstKnownIndex < stored.state.firstKnownIndex else {
                return .unchanged
            }
            try InboundMegolmStore.replaceRatchet(state, capability: .direct, in: &txn)
            return .improved
        }
    }
}

/// What importing one room key did.
enum RoomKeyOutcome: Equatable {
    /// A new session was stored.
    case stored
    /// A known session now starts at a lower index.
    case improved
    /// The store already held the session from this index or lower.
    case unchanged
    /// Malformed, of another algorithm, or contradicting the stored session.
    case refused
}

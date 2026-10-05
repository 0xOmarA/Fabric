internal import FabricCore
internal import FabricCrypto
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore

/// Stores an `m.room_key` received over Olm (EI 1.16 routing table, 1.21).
///
/// The key must be a Megolm session key whose creator signature verifies and whose session is the one the
/// content names. The copy is merged by the decryption service's single upsert with provenance
/// `direct(evidence)`, the sender evidence of the Olm channel that carried it, and its session is noted for the
/// waiting lookup of this transaction (EI 1.20).
///
/// ```swift
/// switch try RoomKeyImport.importDirect(content, from: sender, evidence: evidence, decryption: service, waiting: &waiting, in: &txn) { ... }
/// ```
enum RoomKeyImport {
    /// Imports the room key in `content`, sent by `sender` over the channel `evidence` describes.
    static func importDirect(
        _ content: JSONValue, from sender: UserId, evidence: SenderEvidence, decryption: DecryptionService,
        waiting: inout WaitingSessions, in txn: inout WriteTransaction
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
        let copy = InboundCopy(
            state: state, room: try txn.intern(key.roomId),
            sender: InboundSender(curve: evidence.curve25519, user: try txn.intern(sender), claimedEd25519: evidence.ed25519),
            provenance: .direct(evidence), sharedHistory: key.sharedHistory == true ? .shared : .notShared)
        switch try decryption.merge(copy, waiting: &waiting, in: &txn) {
        case .stored: return .stored
        case .improved, .authenticated: return .improved
        case .unchanged: return .unchanged
        case .rejected: return .refused
        }
    }
}

/// What importing one room key did.
enum RoomKeyOutcome: Equatable {
    /// A new session was stored.
    case stored
    /// A known session now starts at a lower index, or its provenance became authenticated.
    case improved
    /// The store already held the session from this index or lower.
    case unchanged
    /// Malformed, of another algorithm, or contradicting the stored session.
    case refused
}

internal import FabricCore
internal import FabricCrypto
package import FabricStore

/// Whose session an unauthenticated copy is (EI 1.21): the backup, a key export file and a history bundle name
/// the creating device's keys but never its owner, while every stored session records the owner the event
/// sender is checked against (`SenderVerdict`).
///
/// The owner is taken, in order, from the held copy of the same session (whose sender a copy must match
/// anyway, or the merge refuses it), from a stored device with the copy's identity key (and its claimed
/// signing key, when the copy names one), or from the sender of an event waiting for the session together
/// with the claimed signing key. A copy none of these attributes is not stored, so an event is never decrypted
/// as sent by a user the store cannot name; the on-demand backup fetch for a waiting event retries it once
/// that event names its sender.
///
/// One value serves one transaction's batch: the devices found for an identity key are remembered, because a
/// batch of hundreds of sessions usually comes from a handful of devices and each device lookup validates keys.
///
/// ```swift
/// var attribution = SessionAttribution()
/// guard let copy = try attribution.inboundCopy(decoded, room: nid, provenance: .backup(version), in: txn) else { unattributable += 1 }
/// ```
struct SessionAttribution {
    /// The devices found per identity and claimed signing key in this batch; `nil` when none is stored.
    private var devices: [AttributionKey: InboundSender?] = [:]

    /// An attribution with nothing remembered.
    init() {}

    /// The copy to merge, or `nil` when no owner can be established.
    mutating func inboundCopy(
        _ decoded: SessionKeyCopy, room: RoomNid, provenance: SessionProvenance, in txn: borrowing WriteTransaction
    ) throws(StoreFailure) -> InboundCopy? {
        guard let sender = try sender(of: decoded, in: txn) else {
            return nil
        }
        return InboundCopy(state: decoded.state, room: room, sender: sender, provenance: provenance, sharedHistory: decoded.sharedHistory)
    }

    /// The creating device and its owner.
    private mutating func sender(of decoded: SessionKeyCopy, in txn: borrowing WriteTransaction) throws(StoreFailure) -> InboundSender? {
        if let held = try txn.query(HeldSenderQuery.bySession, decoded.state.sessionId.value).first {
            let claimed: Ed25519PublicKey
            if let named = decoded.claimedEd25519 {
                claimed = named
            } else {
                claimed = try Self.key(held.claimed)
            }
            return InboundSender(curve: decoded.senderKey, user: held.user, claimedEd25519: claimed)
        }
        if let device = try device(for: decoded, in: txn) {
            return device
        }
        guard let claimed = decoded.claimedEd25519, let owner = try txn.query(WaitingSenderBySession.first, decoded.session.rawValue).first
        else {
            return nil
        }
        return InboundSender(curve: decoded.senderKey, user: owner, claimedEd25519: claimed)
    }

    /// The stored device with the copy's identity key (and claimed key, when named), remembered per batch.
    private mutating func device(for decoded: SessionKeyCopy, in txn: borrowing WriteTransaction) throws(StoreFailure) -> InboundSender? {
        let key = AttributionKey(curve: decoded.senderKey.bytes, claimed: decoded.claimedEd25519?.bytes)
        if let known = devices[key] {
            return known
        }
        let found = try DeviceStore.devices(withCurve: decoded.senderKey, in: txn).first {
            decoded.claimedEd25519 == nil || $0.ed25519 == decoded.claimedEd25519
        }.map { InboundSender(curve: decoded.senderKey, user: $0.user, claimedEd25519: $0.ed25519) }
        devices[key] = .some(found)
        return found
    }

    /// The held claimed key, validated; a stored key that does not validate is a corrupt row.
    private static func key(_ bytes: [UInt8]) throws(StoreFailure) -> Ed25519PublicKey {
        do {
            return try Ed25519PublicKey(validating: bytes)
        } catch {
            throw .corruptRow(RowLocation(module: .e2ee, column: "inbound_megolm.claimed_ed25519", defect: .outOfRange))
        }
    }
}

/// The identity of a device lookup.
private struct AttributionKey: Hashable {
    /// The identity key bytes.
    let curve: [UInt8]
    /// The claimed signing key bytes, when the copy names one.
    let claimed: [UInt8]?
}

/// The owner and claimed key of a held session, read without opening its ratchet.
private struct HeldSender: SQLRowDecodable, Sendable {
    /// `sender_user_nid`.
    let user: UserNid
    /// `claimed_ed25519`.
    let claimed: [UInt8]

    /// Decodes `sender_user_nid, claimed_ed25519`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        user = try row.userNid(0)
        claimed = try row.blob(1)
    }
}

/// Reads a held session's owner.
private enum HeldSenderQuery: StoreQuery {
    /// By session.
    case bySession

    /// The session ID.
    typealias Bindings = String
    /// The owner and claimed key.
    typealias Row = HeldSender

    /// The SQL.
    var sql: StaticString { "SELECT sender_user_nid, claimed_ed25519 FROM inbound_megolm WHERE session_id = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// The sender of the oldest event waiting for one session.
private enum WaitingSenderBySession: StoreQuery {
    /// The first waiting event.
    case first

    /// The session.
    typealias Bindings = String
    /// The sender's integer.
    typealias Row = UserNid

    /// The SQL.
    var sql: StaticString { "SELECT sender_nid FROM undecryptable WHERE session_id = ? ORDER BY first_seq LIMIT 1" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

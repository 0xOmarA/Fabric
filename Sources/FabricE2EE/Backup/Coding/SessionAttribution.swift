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
/// ```swift
/// guard let copy = try SessionAttribution.inboundCopy(decoded, room: nid, provenance: .backup(version), in: txn) else { unattributable += 1 }
/// ```
enum SessionAttribution {
    /// The copy to merge, or `nil` when no owner can be established.
    static func inboundCopy(
        _ decoded: SessionKeyCopy, room: RoomNid, provenance: SessionProvenance, in txn: borrowing WriteTransaction
    ) throws(StoreFailure) -> InboundCopy? {
        guard let sender = try sender(of: decoded, in: txn) else {
            return nil
        }
        return InboundCopy(state: decoded.state, room: room, sender: sender, provenance: provenance, sharedHistory: decoded.sharedHistory)
    }

    /// The creating device and its owner.
    private static func sender(of decoded: SessionKeyCopy, in txn: borrowing WriteTransaction) throws(StoreFailure) -> InboundSender? {
        if case .found(let held) = try InboundMegolmStore.session(decoded.state.sessionId, in: txn) {
            return InboundSender(curve: decoded.senderKey, user: held.sender.user, claimedEd25519: decoded.claimedEd25519 ?? held.sender.claimedEd25519)
        }
        let devices = try DeviceStore.devices(withCurve: decoded.senderKey, in: txn)
        if let device = devices.first(where: { decoded.claimedEd25519 == nil || $0.ed25519 == decoded.claimedEd25519 }) {
            return InboundSender(curve: decoded.senderKey, user: device.user, claimedEd25519: device.ed25519)
        }
        guard let claimed = decoded.claimedEd25519, let owner = try txn.query(WaitingSenderBySession.first, decoded.session.rawValue).first
        else {
            return nil
        }
        return InboundSender(curve: decoded.senderKey, user: owner, claimedEd25519: claimed)
    }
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

internal import FabricCore
internal import FabricCrypto
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore
internal import os

/// Accepts an `m.forwarded_room_key` received over Olm (EI 1.16 routing table, 1.22, C60, C70).
///
/// A forward is accepted only when every rule holds: it came over an authenticated Olm channel from a stored
/// device (not a pending evidence) of this account's own user, that device is listed and cross-signed by the
/// current self-signing key, the session it carries has an outstanding `key_request` for the same room, and the
/// exported key parses and is the session it names. The copy is merged with provenance `forwarded(by:)`, whose
/// authenticity readers treat as unauthenticated. The creating device's owner is the user whose stored device
/// has the forward's `sender_key` and claimed signing key, or else the sender of the events waiting for the
/// session; a forward that cannot be attributed is refused. Anything else is dropped and logged.
///
/// ```swift
/// switch try ForwardedKeyImport.accept(content, from: sender, channel: evidence, own: device, decryption: service, waiting: &waiting, in: &txn) { ... }
/// ```
enum ForwardedKeyImport {
    /// Imports the forward in `content`, decrypted from an Olm message of `sender` over the channel `channel`.
    static func accept(
        _ content: JSONValue, from sender: UserId, channel: SenderEvidence, own: OwnDevice, decryption: DecryptionService,
        waiting: inout WaitingSessions, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> ForwardOutcome {
        guard sender == own.user, case .device(let forwarderID, _, _) = channel, case .interned(let ownNid) = try txn.lookup(own.user),
            case .found(let forwarder) = try DeviceStore.device(forwarderID, of: ownNid, in: txn),
            case .trusted = try OwnTrustedDevices.standing(of: forwarder, owner: own, in: txn)
        else {
            Log.crypto.notice("forwarded room key from a device that may not forward to us; ignored")
            return .refused(.untrustedForwarder)
        }
        guard let document = try? JSONDocument.parse(content.encoded()), let key = try? ForwardedRoomKeyContent(json: document.root),
            case .megolmV1 = key.algorithm, let exported = try? MegolmExportedKey(base64: key.sessionKey),
            let state = try? Megolm.inbound(importing: exported), state.sessionId.value == key.sessionId.rawValue,
            let creator = try? Curve25519PublicKey(base64: key.senderKey),
            let claimed = try? Ed25519PublicKey(base64: key.senderClaimedEd25519Key)
        else {
            return .refused(.malformed)
        }
        guard let requestedRoom = try KeyRequests.outstanding(key.sessionId, in: txn), case .interned(let room) = try txn.lookup(key.roomId),
            requestedRoom == room
        else {
            Log.crypto.notice("forwarded room key without an outstanding request; ignored")
            return .refused(.unsolicited)
        }
        guard let owner = try creatingUser(curve: creator, claimed: claimed, session: key.sessionId, in: txn) else {
            return .refused(.unattributable)
        }
        let copy = InboundCopy(
            state: state, room: room, sender: InboundSender(curve: creator, user: owner, claimedEd25519: claimed),
            provenance: .forwarded(by: channel), sharedHistory: key.sharedHistory == true ? .shared : .notShared)
        return .merged(try decryption.merge(copy, waiting: &waiting, in: &txn))
    }

    /// The owner of the session's creating device: the stored device with its keys, or the sender of the events
    /// waiting for it.
    private static func creatingUser(
        curve: Curve25519PublicKey, claimed: Ed25519PublicKey, session: FabricCore.MegolmSessionId, in txn: borrowing WriteTransaction
    ) throws(StoreFailure) -> UserNid? {
        if let device = try DeviceStore.devices(withCurve: curve, in: txn).first(where: { $0.ed25519 == claimed }) {
            return device.user
        }
        return try txn.query(WaitingSenderQuery.bySession, session.rawValue).first
    }
}

/// What one forward did.
enum ForwardOutcome: Sendable, Equatable {
    /// Accepted and merged with this outcome.
    case merged(MergeOutcome)
    /// Dropped for this reason.
    case refused(ForwardRefusal)
}

/// Why a forward was dropped.
enum ForwardRefusal: Sendable, Equatable {
    /// Not from a listed, cross-signed device of this account over an authenticated channel.
    case untrustedForwarder
    /// Malformed, of another algorithm, or not the session it names.
    case malformed
    /// No outstanding request for the session in that room.
    case unsolicited
    /// No stored device or waiting event tells whose session it is.
    case unattributable
}

/// The sender of an event waiting for one session.
private enum WaitingSenderQuery: StoreQuery {
    /// By session.
    case bySession

    /// The session.
    typealias Bindings = String
    /// The sender's integer.
    typealias Row = UserNid

    /// The SQL.
    var sql: StaticString { "SELECT sender_nid FROM undecryptable WHERE session_id = ? ORDER BY first_seq LIMIT 1" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

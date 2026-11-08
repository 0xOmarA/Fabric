package import FabricCore
internal import FabricE2EE
package import FabricStore

/// Whether a decrypted message came from a device its owner has not cross-signed (owner decision 16, answer 5; EI
/// 1.23; agent access 8.3, 15.2, 15.4): agent access never shows such a message's text or preview, as the room list's
/// preview (`LatestMessageSource`) and a notification (PN 1.7.10) never show it. It is read at read time through EI's
/// trust graph, as the interface reads it, so a device its owner cross-signs later shows the text at the next read.
///
/// ```swift
/// let trust = try SenderDeviceTrust.read(account: scope.account, in: snapshot)
/// let latest = try trust.latest(event, in: snapshot)
/// ```
package struct SenderDeviceTrust: Sendable {
    /// This device of the account, whose trust decides the authenticity of its own user's messages; absent for a store
    /// bound to no one, which holds no decryption.
    private let own: OwnDevice?

    /// The trust of `account`'s store, whose binding names its user and this device.
    package static func read(account: AccountKey, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> SenderDeviceTrust {
        switch try IdentityBindingStore.identity(in: snapshot) {
        case .bound(let user, let device): SenderDeviceTrust(own: OwnDevice(user: user, device: device, account: account))
        case .unbound: SenderDeviceTrust(own: nil)
        }
    }

    /// Whether `decrypted`, sent by `sender`, came from a device its owner has not cross-signed (`notCrossSigned`).
    func unverifiedDevice(of decrypted: DecryptedEvent, sentBy sender: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        guard let own else {
            return false
        }
        return try TrustGraph.authenticity(of: decrypted, sentBy: sender, own: own, in: snapshot) == .notCrossSigned
    }

    /// Whether the stored event `nid`, sent by `sender`, decrypted from a device its owner has not cross-signed; an event
    /// that is not decrypted is not.
    func unverifiedDevice(of nid: EventNid, sentBy sender: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        guard case .decrypted(let decrypted) = try DecryptedPayloadReader().read(nid, in: snapshot) else {
            return false
        }
        return try unverifiedDevice(of: decrypted, sentBy: sender, in: snapshot)
    }

    /// Who sent the stored event `event`, when, and whether it decrypted from a device its owner has not cross-signed;
    /// `nil` when the store does not hold it.
    package func latest(_ event: EventId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> SentEventFacts? {
        guard case .interned(let reference) = try snapshot.lookup(event), let stored = try snapshot.query(RelationEventQuery.byNid, reference.nid).first,
            case .interned(let sender) = try snapshot.identifier(of: stored.sender)
        else {
            return nil
        }
        let unverified = stored.type == "m.room.encrypted" ? try unverifiedDevice(of: reference.nid, sentBy: sender, in: snapshot) : false
        return SentEventFacts(sender: sender, at: ServerInstant(milliseconds: stored.originTimestamp), unverifiedDevice: unverified)
    }
}

/// Who sent a stored event and when, and whether its sending device is one its owner has not cross-signed.
package struct SentEventFacts: Sendable, Hashable {
    /// The sender.
    package let sender: UserId
    /// When it was sent, on its server's clock.
    package let at: ServerInstant
    /// Whether it decrypted from a device its owner has not cross-signed, so its text is never shown.
    package let unverifiedDevice: Bool
}

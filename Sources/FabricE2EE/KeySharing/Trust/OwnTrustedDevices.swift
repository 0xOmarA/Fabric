internal import FabricCore
internal import FabricCrypto
internal import FabricStore
internal import os

/// The one answer to "may this own device be trusted" (EI 1.22, 1.23, 1.24; spec lines 1345 to 1350; C64): listed,
/// with the keys first seen for its ID, cross-signed by the stored self-signing key, and that key's master is one this
/// Mac trusts by its own record (`TrustGraph.ownMaster`: it holds the master's private half, or verified that master
/// itself), never because the server lists it. A master key the server publishes and this Mac neither made nor
/// verified (a reset elsewhere, or a server planting keys of its own) leaves every other own device untrusted until the
/// person verifies again: no secret, no forwarded key and no backup trust goes through it, and the identity change is
/// what the person is shown (`TrustGraph.ownIdentity`).
///
/// Every caller that sends a secret or a key to an own device, accepts one from it, asks it, counts its signature on a
/// backup, or asks whether this device itself is verified, asks here. `SendToDeviceKind` asks again on a fresh
/// snapshot before each attempt of the `PUT` that carries a secret or a forwarded key, so the answer goes only to a
/// device trusted at the moment it leaves, read from the store and not from the decision that queued it.
///
/// ```swift
/// let targets = try OwnTrustedDevices.others(of: own, in: txn)
/// switch try OwnTrustedDevices.standing(of: requester, owner: own, in: txn) { ... }
/// ```
enum OwnTrustedDevices {
    /// The to-device event types that carry a secret or a room key to an own device on request; each attempt to send
    /// one carries only the own devices trusted at that moment.
    static let ownTrustedOnly: Set<String> = ["m.secret.send", "m.forwarded_room_key"]

    /// The IDs of the own devices other than `device` that may be asked for keys, in ID order.
    static func others<Source: ReadableTransaction & ~Copyable>(of device: OwnDevice, in source: borrowing Source) throws(StoreFailure) -> [DeviceId] {
        guard case .interned(let user) = try source.lookup(device.user), case .trusted = try TrustGraph.ownMaster(of: device, in: source) else {
            return []
        }
        var trusted: [DeviceId] = []
        for stored in try DeviceStore.devices(of: user, in: source) where stored.id != device.device {
            if case .trusted = try standing(of: stored, owner: device, in: source) {
                trusted.append(stored.id)
            }
        }
        return trusted
    }

    /// Whether `stored`, a device of this account, may be trusted with keys and secrets.
    static func standing<Source: ReadableTransaction & ~Copyable>(
        of stored: StoredDevice, owner device: OwnDevice, in source: borrowing Source
    ) throws(StoreFailure) -> OwnDeviceStanding {
        guard case .listed = stored.listing, case .none = stored.conflict, case .trusted = try TrustGraph.ownMaster(of: device, in: source)
        else {
            return .untrusted
        }
        switch try DeviceCrossSigning.verdict(for: stored, owner: device.user, in: source) {
        case .crossSigned: return .trusted
        case .notCrossSigned: return .untrusted
        }
    }

    /// Whether this device itself is verified: trusted by the same rule as any other own device.
    static func thisDevice<Source: ReadableTransaction & ~Copyable>(_ device: OwnDevice, in source: borrowing Source) throws(StoreFailure)
        -> OwnDeviceStanding
    {
        guard case .interned(let user) = try source.lookup(device.user),
            case .found(let stored) = try DeviceStore.device(device.device, of: user, in: source)
        else {
            return .untrusted
        }
        return try standing(of: stored, owner: device, in: source)
    }

    /// The recipients of an encrypted to-device event of `type` that may receive it now: every recipient for a type
    /// outside `ownTrustedOnly`; for a secret or a forwarded key, only the own devices whose stored row still carries
    /// the recipient's keys and that are trusted in `txn`.
    static func admitted<Source: ReadableTransaction & ~Copyable>(
        _ recipients: [ToDeviceRecipient], of type: EventType, owner device: OwnDevice, in source: borrowing Source
    ) throws(StoreFailure) -> [ToDeviceRecipient] {
        guard ownTrustedOnly.contains(type.rawValue) else {
            return recipients
        }
        var admitted: [ToDeviceRecipient] = []
        for recipient in recipients {
            guard recipient.user == device.user, case .interned(let user) = try source.lookup(device.user),
                case .found(let stored) = try DeviceStore.device(recipient.device, of: user, in: source),
                stored.curve25519 == recipient.curve25519, stored.ed25519 == recipient.ed25519,
                case .trusted = try standing(of: stored, owner: device, in: source)
            else {
                continue
            }
            admitted.append(recipient)
        }
        if admitted.count < recipients.count {
            Log.crypto.notice(
                "\(type.rawValue, privacy: .public) withheld from \(recipients.count - admitted.count, privacy: .public) own devices no longer trusted")
        }
        return admitted
    }
}

/// Whether an own device may receive keys.
enum OwnDeviceStanding: Sendable, Equatable {
    /// Listed and cross-signed by the self-signing key of a master key this Mac trusts.
    case trusted
    /// Deleted, with refused keys, not cross-signed, or signed under a master key this Mac does not trust.
    case untrusted
}

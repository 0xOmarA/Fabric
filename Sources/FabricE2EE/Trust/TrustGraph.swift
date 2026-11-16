package import FabricCore
package import FabricCrypto
package import FabricStore

/// The one trust function (EI 1.23, E8): evaluates user, device, own-identity and message trust at read time
/// from stored inputs (device rows, cross-signing keys, pins, private keys, session provenance, recorded
/// senders), so a change to any input shows in the next read and nothing is stored as a computed shield.
///
/// Every evaluation is a pure read over a reader snapshot or the owner's write transaction; the encryption
/// service, the verification machine and ES's readers all ask here.
///
/// ```swift
/// let state = try TrustGraph.userIdentity(of: bob, in: snapshot)
/// let trust = try TrustGraph.deviceTrust(of: bob, device: bobDevice, own: own, in: snapshot)
/// ```
package enum TrustGraph {
    /// The identity state of `user` (the own user included), from the stored master key and its pin.
    package static func userIdentity<Source: TrustSource & ~Copyable>(of user: UserId, in source: borrowing Source)
        throws(StoreFailure) -> UserIdentityState
    {
        guard case .interned(let nid) = try source.lookup(user), case .found(let master) = try validMaster(of: nid, in: source) else {
            return .noIdentity
        }
        switch try IdentityPins.pin(of: nid, in: source) {
        case .confirmedAbsent:
            return .pinned
        case .found(let pin) where pin.masterKey != master.bytes:
            return pin.state == .verified || pin.state == .verifiedThenChanged ? .verifiedThenChanged : .changedUnacknowledged
        case .found(let pin):
            switch pin.state {
            case .pinned: return .pinned
            case .verified: return .verified
            case .changedUnacknowledged: return .changedUnacknowledged
            case .verifiedThenChanged: return .verifiedThenChanged
            }
        }
    }

    /// Whether this account trusts its own published master key, by this Mac's own record only: it verified that key
    /// itself (a `verified` pin on it, written by a verification, an unlock or this Mac's own upload), or it holds the
    /// master private key that derives it. Holding the self-signing private key is no evidence: a server can publish a
    /// master key of its own that signs this Mac's self-signing key (C64).
    package static func ownMaster<Source: TrustSource & ~Copyable>(of own: OwnDevice, in source: borrowing Source)
        throws(StoreFailure) -> OwnMasterStanding
    {
        guard case .interned(let nid) = try source.lookup(own.user), case .found(let master) = try validMaster(of: nid, in: source)
        else {
            return .noIdentity
        }
        if case .found(let pin) = try IdentityPins.pin(of: nid, in: source), pin.state == .verified, pin.masterKey == master.bytes {
            return .trusted(master)
        }
        if case .found(let held) = try PrivateKeyStore.key(.master, in: source), held.publicKey == master.bytes {
            return .trusted(master)
        }
        return .untrusted(master)
    }

    /// This account's own identity state; `secretStorage` is DC's report on the secret-storage account data.
    package static func ownIdentity<Source: TrustSource & ~Copyable>(
        of own: OwnDevice, secretStorage: SecretStorageState, in source: borrowing Source
    ) throws(StoreFailure) -> OwnIdentityState {
        guard case .loaded(let recovery) = secretStorage, case .interned(let nid) = try source.lookup(own.user),
            case .found(let tracked) = try TrackedUserStore.user(nid, in: source), tracked.listState != .neverQueried
        else {
            return .loading
        }
        guard case .found(let master) = try validMaster(of: nid, in: source) else {
            return .noIdentity
        }
        if case .found(let pin) = try IdentityPins.pin(of: nid, in: source), let change = change(of: pin, current: master) {
            return .identityChanged(change)
        }
        if case .trusted = try OwnTrustedDevices.thisDevice(own, in: source) {
            return .verified
        }
        return .thisDeviceUnverified(VerificationOptions(verifiers: try verifiers(of: own, in: source), recovery: recovery))
    }

    /// The own devices other than this one that are listed, keep their first keys and are cross-signed by the published
    /// self-signing key: the devices this one can verify with, in ID order. They are candidates, not trusted devices: a
    /// device not verified yet trusts no master key, and the verification (whose MACs cover the master key) is what makes
    /// it trust one. Nothing is sent to them because they are listed here; secrets go only to `OwnTrustedDevices`.
    package static func verifiers<Source: TrustSource & ~Copyable>(of own: OwnDevice, in source: borrowing Source)
        throws(StoreFailure) -> [DeviceId]
    {
        guard case .interned(let nid) = try source.lookup(own.user) else {
            return []
        }
        var found: [DeviceId] = []
        for device in try DeviceStore.devices(of: nid, in: source) where device.id != own.device {
            guard case .listed = device.listing, case .none = device.conflict,
                case .crossSigned = try DeviceCrossSigning.verdict(for: device, owner: own.user, in: source)
            else {
                continue
            }
            found.append(device.id)
        }
        return found.sorted { $0.rawValue < $1.rawValue }
    }

    /// How far device `device` of `user` can be trusted.
    package static func deviceTrust<Source: TrustSource & ~Copyable>(
        of user: UserId, device: DeviceId, own: OwnDevice, in source: borrowing Source
    ) throws(StoreFailure) -> DeviceTrust {
        guard case .interned(let nid) = try source.lookup(user), case .found(let stored) = try DeviceStore.device(device, of: nid, in: source)
        else {
            return .unknown
        }
        return try deviceTrust(of: stored, owner: user, own: own, in: source)
    }

    /// How far a stored device of `owner` can be trusted.
    static func deviceTrust<Source: TrustSource & ~Copyable>(
        of stored: StoredDevice, owner: UserId, own: OwnDevice, in source: borrowing Source
    ) throws(StoreFailure) -> DeviceTrust {
        if case .serverChangedKeys = stored.conflict {
            return .keysConflict
        }
        if case .deleted = stored.listing {
            return .deleted
        }
        let identity = try userIdentity(of: owner, in: source)
        switch identity {
        case .noIdentity: return .identitylessDevice
        case .changedUnacknowledged, .verifiedThenChanged: return .ownerIdentityChanged
        case .pinned, .verified: break
        }
        guard case .crossSigned = try DeviceCrossSigning.verdict(for: stored, owner: owner, in: source) else {
            return .notCrossSigned
        }
        if owner == own.user {
            if case .trusted = try ownMaster(of: own, in: source) {
                return .verified
            }
            return .crossSignedUnverifiedUser
        }
        return identity == .verified ? .verified : .crossSignedUnverifiedUser
    }

    /// The authenticity of a decrypted event sent by `sender`.
    package static func authenticity<Source: TrustSource & ~Copyable>(
        of event: DecryptedEvent, sentBy sender: UserId, own: OwnDevice, in source: borrowing Source
    ) throws(StoreFailure) -> MessageAuthenticity {
        switch event.provenance {
        case .backup, .imported, .forwarded:
            return .unauthenticatedSource(event.provenance)
        case .historyBundle(let inviter):
            return .sharedByInviter(inviter)
        case .ownOutbound:
            return .verified
        case .direct:
            break
        }
        if case .otherUsersDevice(let owner) = event.sender.binding {
            return .otherUsersDevice(owner)
        }
        guard case .device(let id, _, let ed25519) = event.sender.evidence else {
            return .notCrossSigned
        }
        guard case .interned(let nid) = try source.lookup(sender), case .found(let stored) = try DeviceStore.device(id, of: nid, in: source),
            stored.ed25519 == ed25519
        else {
            return .notCrossSigned
        }
        switch try deviceTrust(of: stored, owner: sender, own: own, in: source) {
        case .verified: return .verified
        case .crossSignedUnverifiedUser: return .crossSignedUnverifiedUser
        case .identitylessDevice: return .identitylessDevice
        case .ownerIdentityChanged: return .senderIdentityChanged
        case .deleted: return .deletedDevice(event.sender.evidence)
        case .notCrossSigned, .keysConflict, .unknown: return .notCrossSigned
        }
    }

    /// Whether `user`'s device list is followed and waiting for a query (`neverQueried` or `dirty`, EI 1.14), so a
    /// `notCrossSigned` verdict on a message they sent may still change: the sending device may not be stored yet (its
    /// recorded sender is upgraded when the list arrives, 1.16 step 4) or its signatures may be out of date. A `fresh`
    /// list is settled, and so is a `failing` one, whose server could not answer; an unfollowed user has no query to
    /// wait for.
    package static func isListAwaitingQuery<Source: TrustSource & ~Copyable>(of user: UserId, in source: borrowing Source)
        throws(StoreFailure) -> Bool
    {
        guard case .interned(let nid) = try source.lookup(user), case .found(let tracked) = try TrackedUserStore.user(nid, in: source),
            case .tracked = tracked.tracking
        else {
            return false
        }
        switch tracked.listState {
        case .neverQueried, .dirty: return true
        case .fresh, .failing: return false
        }
    }

    /// The change a pin records against the published master key: a pin on another key (not observed yet), or
    /// a pin in one of the two changed states; `nil` when the pin holds the published key unchanged.
    static func change(of pin: StoredPin, current: Ed25519PublicKey) -> IdentityChange? {
        let wasVerified = pin.state == .verified || pin.state == .verifiedThenChanged
        let previousBytes: [UInt8]? =
            switch pin.state {
            case _ where pin.masterKey != current.bytes: pin.previousKey ?? pin.masterKey
            case .changedUnacknowledged, .verifiedThenChanged: pin.previousKey
            case .pinned, .verified: nil
            }
        guard let previousBytes, let previous = try? Ed25519PublicKey(validating: previousBytes) else {
            return nil
        }
        return IdentityChange(previous: previous, current: current, previousStanding: wasVerified ? .verified : .pinned)
    }

    /// The valid master key stored for `user`.
    static func validMaster<Source: CryptoStateSource & ~Copyable>(of user: UserNid, in source: borrowing Source)
        throws(StoreFailure) -> ValidMasterLookup
    {
        guard case .found(let stored) = try CrossSigningKeys.key(.master, of: user, in: source), stored.validity == .valid,
            let key = try? Ed25519PublicKey(validating: stored.publicKey)
        else {
            return .confirmedAbsent
        }
        return .found(key)
    }
}

/// Whether this account trusts its own master key.
package enum OwnMasterStanding: Sendable, Equatable {
    /// No valid master key is published.
    case noIdentity
    /// Published and trusted (verified, or a matching private key is held).
    case trusted(Ed25519PublicKey)
    /// Published but not trusted by this device yet.
    case untrusted(Ed25519PublicKey)
}

/// A user's valid master key, if stored.
enum ValidMasterLookup: Sendable, Equatable {
    /// The valid key.
    case found(Ed25519PublicKey)
    /// No valid master key is stored.
    case confirmedAbsent
}

/// A transaction the trust graph reads through: crypto-state reads plus the user interning lookups.
package protocol TrustSource: CryptoStateSource, ~Copyable {
    /// Whether the user ID is interned.
    func lookup(_ user: UserId) throws(StoreFailure) -> InternLookup<UserNid>
    /// The user ID an interned number stands for.
    func identifier(of user: UserNid) throws(StoreFailure) -> InternLookup<UserId>
}

/// A reader snapshot serves trust reads in any process.
extension ReadTransaction: TrustSource {}

/// The owner's write transaction serves trust reads of the state it is about to change.
extension WriteTransaction: TrustSource {}

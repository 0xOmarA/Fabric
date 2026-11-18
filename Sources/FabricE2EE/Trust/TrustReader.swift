package import FabricCore
package import FabricStore
internal import FabricJSON
internal import FabricProtocol

/// ES's read access to trust (EI 5.1 `TrustReader`): own identity state, user identity states, device trust and
/// message authenticity, all evaluated by `TrustGraph` on a reader snapshot in any process.
///
/// Surfaces re-read on `trust` and `decryption` change records; nothing here caches.
///
/// ```swift
/// let reader = TrustReader(device: own)
/// let banner = try reader.ownIdentity(secretStorage: dataCore.secretStorageState, in: snapshot)
/// let shield = try reader.authenticity(of: eventNid, sentBy: sender, in: snapshot)
/// ```
package struct TrustReader: Sendable {
    /// This device.
    private let device: OwnDevice

    /// A reader for `device`'s account.
    package init(device: OwnDevice) {
        self.device = device
    }

    /// This account's own identity state.
    package func ownIdentity(secretStorage: SecretStorageState, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> OwnIdentityState
    {
        try TrustGraph.ownIdentity(of: device, secretStorage: secretStorage, in: snapshot)
    }

    /// The identity state of `user`.
    package func userIdentity(of user: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> UserIdentityState {
        try TrustGraph.userIdentity(of: user, in: snapshot)
    }

    /// The trust of one device of `user`.
    package func deviceTrust(of user: UserId, device id: DeviceId, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> DeviceTrust
    {
        try TrustGraph.deviceTrust(of: user, device: id, own: device, in: snapshot)
    }

    /// The devices of `user` the server lists that `user` has not cross-signed although they publish an identity
    /// (`DeviceTrust.notCrossSigned`), in device ID order: the devices the sharing policy withholds room keys from under
    /// every setting, and whose messages are hidden behind Show Message. A user whose identity changed, or who publishes
    /// none, has none here (their devices read `ownerIdentityChanged` or `identitylessDevice`); a device the server no
    /// longer lists, or listed with other keys (C64), is not counted.
    package func unsignedDevices(of user: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [DeviceId] {
        guard case .interned(let nid) = try snapshot.lookup(user) else {
            return []
        }
        var unsigned: [DeviceId] = []
        for stored in try DeviceStore.devices(of: nid, in: snapshot) where stored.listing == .listed {
            if try TrustGraph.deviceTrust(of: stored, owner: user, own: device, in: snapshot) == .notCrossSigned {
                unsigned.append(stored.id)
            }
        }
        return unsigned
    }

    /// `unsignedDevices(of:)` with each device's name as its server shares it (`unsigned.device_display_name`), nil
    /// where it shares none: what a list of people with devices they have not verified names each device by.
    package func unsignedDeviceNames(of user: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [NamedDevice] {
        guard case .interned(let nid) = try snapshot.lookup(user) else {
            return []
        }
        var named: [NamedDevice] = []
        for stored in try DeviceStore.devices(of: nid, in: snapshot) where stored.listing == .listed {
            guard try TrustGraph.deviceTrust(of: stored, owner: user, own: device, in: snapshot) == .notCrossSigned else {
                continue
            }
            let object = try? DeviceKeysObject(json: try JSONDocument.parse(stored.signedJSON).root)
            named.append(NamedDevice(id: stored.id, name: object?.unsigned?.deviceDisplayName))
        }
        return named
    }

    /// Whether `user`'s device list could not be read: their server did not answer the last queries (EI 1.14, `failing`),
    /// or the list is being asked for again after that and no query has answered for it since.
    package func deviceListFailing(of user: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        guard case .interned(let nid) = try snapshot.lookup(user), case .found(let tracked) = try TrackedUserStore.user(nid, in: snapshot),
            tracked.tracking == .tracked
        else {
            return false
        }
        switch tracked.listState {
        case .failing: return true
        case .dirty: return tracked.consecutiveFailures > 0
        case .neverQueried, .fresh: return false
        }
    }

    /// The authenticity of a decrypted event sent by `sender`.
    package func authenticity(of event: DecryptedEvent, sentBy sender: UserId, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> MessageAuthenticity
    {
        try TrustGraph.authenticity(of: event, sentBy: sender, own: device, in: snapshot)
    }

    /// The authenticity of the stored decryption of `event` sent by `sender`, or why there is none.
    package func authenticity(of event: EventNid, sentBy sender: UserId, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> AuthenticityRead
    {
        switch try DecryptedPayloadReader().read(event, in: snapshot) {
        case .decrypted(let decrypted):
            return .decrypted(try TrustGraph.authenticity(of: decrypted, sentBy: sender, own: device, in: snapshot))
        case .undecryptable(let reason):
            return .undecryptable(reason)
        case .noRecord:
            return .noRecord
        }
    }
}

/// The authenticity of one event's decryption.
package enum AuthenticityRead: Sendable, Equatable {
    /// Decrypted, with this authenticity.
    case decrypted(MessageAuthenticity)
    /// Not decrypted, for this reason.
    case undecryptable(UndecryptableReason)
    /// No decryption record (not encrypted, redacted, or not processed yet).
    case noRecord
}

/// A device and the name its owner gave it, as the server shares it.
package struct NamedDevice: Sendable, Equatable {
    /// The device.
    package let id: DeviceId
    /// Its name, nil where the server shares none.
    package let name: String?
}

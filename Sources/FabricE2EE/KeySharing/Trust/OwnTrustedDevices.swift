internal import FabricCore
internal import FabricStore

/// This account's other devices that key sharing may talk to (EI 1.22, spec lines 1345 to 1350): listed, with
/// the keys first seen for their IDs, and cross-signed by the current self-signing key.
///
/// ```swift
/// let targets = try OwnTrustedDevices.others(of: own, in: txn)
/// switch try OwnTrustedDevices.standing(of: requester, owner: own, in: txn) { ... }
/// ```
enum OwnTrustedDevices {
    /// The IDs of the own devices other than `device` that may be asked for keys, in ID order.
    static func others(of device: OwnDevice, in txn: borrowing WriteTransaction) throws(StoreFailure) -> [DeviceId] {
        guard case .interned(let user) = try txn.lookup(device.user) else {
            return []
        }
        var trusted: [DeviceId] = []
        for stored in try DeviceStore.devices(of: user, in: txn) where stored.id != device.device {
            if case .trusted = try standing(of: stored, owner: device, in: txn) {
                trusted.append(stored.id)
            }
        }
        return trusted
    }

    /// Whether `stored`, a device of this account, may receive keys.
    static func standing<Source: CryptoStateSource & ~Copyable>(
        of stored: StoredDevice, owner device: OwnDevice, in source: borrowing Source
    ) throws(StoreFailure) -> OwnDeviceStanding {
        guard case .listed = stored.listing, case .none = stored.conflict else {
            return .untrusted
        }
        switch try DeviceCrossSigning.verdict(for: stored, owner: device.user, in: source) {
        case .crossSigned: return .trusted
        case .notCrossSigned: return .untrusted
        }
    }
}

/// Whether an own device may receive keys.
enum OwnDeviceStanding: Sendable, Equatable {
    /// Listed and cross-signed by the current self-signing key.
    case trusted
    /// Deleted, with refused keys, or not cross-signed.
    case untrusted
}

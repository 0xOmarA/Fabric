internal import FabricCore
internal import FabricStore

/// The devices a history bundle may go to (EI 1.30 step 6, spec MUST): the invitee's devices the server lists,
/// whose keys never changed, and that are cross-signed by the invitee's current self-signing key. A device that
/// is not correctly cross-signed by its owner never receives a bundle, because it could be an
/// attacker-controlled device collecting history.
///
/// ```swift
/// let recipients = try HistoryRecipients.crossSigned(bob, in: txn)
/// ```
enum HistoryRecipients {
    /// The cross-signed devices of `invitee`, in ID order.
    static func crossSigned(_ invitee: UserId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> [ToDeviceRecipient] {
        guard case .interned(let nid) = try txn.lookup(invitee) else {
            return []
        }
        var recipients: [ToDeviceRecipient] = []
        for device in try DeviceStore.devices(of: nid, in: txn) {
            guard case .listed = device.listing, case .none = device.conflict,
                case .crossSigned = try DeviceCrossSigning.verdict(for: device, owner: invitee, in: txn)
            else {
                continue
            }
            recipients.append(ToDeviceRecipient(user: invitee, device: device))
        }
        return recipients.sorted { $0.device.rawValue < $1.device.rawValue }
    }
}

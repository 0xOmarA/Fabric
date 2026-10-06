internal import FabricCore
internal import FabricProtocol
internal import FabricStore

/// Which devices a session's key goes to, and which are told it is withheld (EI 1.17, 1.18): the recipients'
/// listed devices, minus this device and devices whose keys the server changed (never recipients, C64), each
/// with the sharing policy's verdict; verification shares with every listed device of both users and never
/// consults the policy.
///
/// ```swift
/// let plan = try SharePlanner(own: own).plan(users, purpose: .roomEvent, policy: policy, unsettled: pending, in: txn)
/// ```
struct SharePlanner {
    /// This device; never a recipient of its own keys (it holds the session).
    let own: OwnDevice

    /// The plan for `users`; users in `unsettled` whose list never arrived and who have no known device become
    /// deferred recipients.
    func plan(
        _ users: [UserNamed], purpose: SendPurpose, policy: SharingPolicy, unsettled: Set<UserNid>,
        in txn: borrowing WriteTransaction
    ) throws(StoreFailure) -> SharePlan {
        var devices: [PlannedDevice] = []
        var deferred: [UserNamed] = []
        for user in users {
            let candidates = try DeviceStore.devices(of: user.nid, in: txn).filter { device in
                device.listing == .listed && device.conflict == .none && !(user.id == own.user && device.id == own.device)
            }
            if candidates.isEmpty {
                if unsettled.contains(user.nid), !Self.ownUser(user, of: own) {
                    deferred.append(user)
                }
                continue
            }
            switch purpose {
            case .verification:
                devices += candidates.map { PlannedDevice(user: user, device: $0, verdict: .share) }
            case .roomEvent:
                let identity = try IdentityStandings.identity(of: user.nid, in: txn)
                for device in candidates {
                    let verdict = try policy.evaluate(identity: identity) { () throws(StoreFailure) in
                        try IdentityStandings.signing(of: device, owner: user.id, in: txn)
                    }
                    devices.append(PlannedDevice(user: user, device: device, verdict: verdict))
                }
            }
        }
        return SharePlan(devices: devices, deferred: deferred)
    }

    /// Whether `user` is this account's own user, which is never deferred: its other devices are found by its
    /// own list, and this device holds the session.
    private static func ownUser(_ user: UserNamed, of own: OwnDevice) -> Bool {
        user.id == own.user
    }
}

/// The devices a session's key is meant for, with the policy's verdict, and the users still without a list.
struct SharePlan: Sendable {
    /// Every candidate device with its verdict.
    let devices: [PlannedDevice]
    /// Users whose list did not arrive within the bound and who have no known device.
    let deferred: [UserNamed]

    /// The planned device `device` of `user`, if it is a candidate.
    func device(_ device: DeviceId, of user: UserNid) -> PlannedDevice? {
        devices.first { $0.user.nid == user && $0.device.id == device }
    }

    /// The users the plan covers, devices and deferred recipients alike.
    var users: Set<UserNid> {
        Set(devices.map(\.user.nid)).union(deferred.map(\.nid))
    }
}

/// One candidate device and what the policy decided for it.
struct PlannedDevice: Sendable {
    /// Its owner.
    let user: UserNamed
    /// The stored device.
    let device: StoredDevice
    /// Share or withhold.
    let verdict: DeviceVerdict

    /// The device as a to-device recipient.
    var recipient: ToDeviceRecipient {
        ToDeviceRecipient(user: user.id, device: device)
    }

    /// The device's address.
    var address: DeviceAddress {
        DeviceAddress(user: user.id, device: device.id)
    }
}

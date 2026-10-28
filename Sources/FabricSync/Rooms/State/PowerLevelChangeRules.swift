internal import FabricCore
internal import FabricProtocol

/// Auth rules 10.4 to 10.10 (`rooms/v12.md`, the same from version 1 apart from 10.4) for one sender's replacement of
/// the room's power levels: which current and new values the sender's power may touch.
///
/// A top-level level counts as altered when it is added, changed or removed, so its presence is compared, not only
/// its value (`RoomPowerLevels.stated`). Entries are walked in byte order, so the violation reported for a change
/// that breaks several rules is always the same one.
///
/// ```swift
/// let verdict = PowerLevelChangeRules(own: facts.power(of: me), creators: facts.creators, sender: me).check(from: current, to: proposed)
/// ```
struct PowerLevelChangeRules {
    /// The sender's current power.
    let own: EffectivePower
    /// The room's creators.
    let creators: RoomCreators
    /// The sender, whose own `users` entry 10.9 leaves out.
    let sender: UserId

    /// The first part of rule 10 that replacing `current` with `proposed` breaks, or allowed.
    func check(from current: RoomPowerLevels, to proposed: RoomPowerLevels) -> CapabilityVerdict {
        if creators.privilege == .aboveEveryInteger, let listed = creators.users.first(where: { proposed.users[$0] != nil }) {
            return .denied(.powerLevelChange(.creatorListed(listed)))
        }
        guard case .event = current.source else {
            return .allowed
        }
        if let scalar = PowerLevelScalar.allCases.first(where: { breaksTopLevel($0, current, proposed) }) {
            return .denied(.powerLevelChange(.levelAboveOwn(scalar)))
        }
        if let type = alteredAboveOwn(current.events, proposed.events) {
            return .denied(.powerLevelChange(.eventLevelAboveOwn(type)))
        }
        if let key = alteredAboveOwn(current.notifications, proposed.notifications) {
            return .denied(.powerLevelChange(.notificationLevelAboveOwn(key)))
        }
        return users(current.users, proposed.users)
    }

    /// Rule 10.6: an added, changed or removed top-level level whose current or new value is above the sender's power.
    private func breaksTopLevel(_ scalar: PowerLevelScalar, _ current: RoomPowerLevels, _ proposed: RoomPowerLevels) -> Bool {
        let was = current.stated.contains(scalar) ? current.value(of: scalar) : nil
        let now = proposed.stated.contains(scalar) ? proposed.value(of: scalar) : nil
        guard was != now else {
            return false
        }
        return above(was) || above(now)
    }

    /// Rules 10.7 and 10.8: the first key, in order, whose entry is changed, added or removed with a current or new
    /// value above the sender's power.
    private func alteredAboveOwn<Key: Comparable>(_ current: [Key: Int64], _ proposed: [Key: Int64]) -> Key? {
        Set(current.keys).union(proposed.keys).sorted().first { key in
            let was = current[key]
            let now = proposed[key]
            return was != now && (above(was) || above(now))
        }
    }

    /// Rules 10.9 and 10.10, in user order: another user's entry changed or removed while its current value is at or
    /// above the sender's power, or any entry added or changed to a value above it.
    private func users(_ current: [UserId: Int64], _ proposed: [UserId: Int64]) -> CapabilityVerdict {
        for user in Set(current.keys).union(proposed.keys).sorted() {
            let was = current[user]
            let now = proposed[user]
            guard was != now else {
                continue
            }
            if user != sender, let was, EffectivePower.level(was) >= own {
                return .denied(.powerLevelChange(.userAtOrAboveOwn(user)))
            }
            if above(now) {
                return .denied(.powerLevelChange(.userRaisedAboveOwn(user)))
            }
        }
        return .allowed
    }

    /// Whether a present value is above the sender's power.
    private func above(_ value: Int64?) -> Bool {
        guard let value else {
            return false
        }
        return EffectivePower.level(value) > own
    }
}

package import FabricCore
package import FabricProtocol

/// Facts about the room and the user that conditions read (PN 1.6.2), built by DC's `PushContextSource`
/// inside the transaction and never cached (backbone 3.5).
///
/// Each fact is `Knowledge`: a fact that is not `.known` makes the conditions that need it `unknown`, never
/// "no match", so missing context yields an `undetermined` decision instead of a silent one (C4).
package struct PushEvaluationContext: Sendable {
    /// The account's user ID.
    package let ownUserId: UserId
    /// The user's display name in this room (for `contains_display_name`).
    package let ownDisplayName: Knowledge<UserText>
    /// Joined members (`m.joined_member_count` of the room summary).
    package let joinedMemberCount: Knowledge<Int>
    /// The sender's effective power level (room version rules, v12 creators above every integer).
    package let senderPower: Knowledge<EffectivePower>
    /// Levels required per `notifications` key (default `room: 50`).
    package let notificationPowers: Knowledge<NotificationPowers>

    /// A context of the given facts.
    package init(
        ownUserId: UserId, ownDisplayName: Knowledge<UserText>, joinedMemberCount: Knowledge<Int>, senderPower: Knowledge<EffectivePower>,
        notificationPowers: Knowledge<NotificationPowers>
    ) {
        self.ownUserId = ownUserId
        self.ownDisplayName = ownDisplayName
        self.joinedMemberCount = joinedMemberCount
        self.senderPower = senderPower
        self.notificationPowers = notificationPowers
    }
}

/// The levels a sender needs per `notifications` key of `m.room.power_levels` (spec: `room` defaults to 50,
/// other keys have no default).
package struct NotificationPowers: Sendable, Equatable {
    /// The levels the power levels list, by key.
    package let levels: [NotificationPowerKey: Int64]

    /// The levels of a room's power levels, read under its version's rules (FabricProtocol).
    package init(_ powerLevels: RoomPowerLevels) {
        self.init(levels: powerLevels.notifications.reduce(into: [NotificationPowerKey: Int64]()) { $0[NotificationPowerKey($1.key)] = $1.value })
    }

    /// Explicit levels by key.
    package init(levels: [NotificationPowerKey: Int64]) {
        self.levels = levels
    }

    /// The level needed for `key`: the listed level, 50 for an unlisted `room`, and `nil` for any other
    /// unlisted key, which no sender has permission for (ruma does the same).
    package func requiredLevel(for key: NotificationPowerKey) -> Int64? {
        levels[key] ?? (key == .room ? 50 : nil)
    }
}

/// Context the evaluator lacked.
package enum ContextNeed: Sendable, Hashable {
    /// Power levels or the create event of the room.
    case powerLevels
    /// The joined member count.
    case memberCount
    /// The user's display name in the room.
    case displayName
}

/// Supplies the evaluation context of an event and records fetches of missing context (BB G2: declared here,
/// at the lowest consuming level, implemented by DC in FabricSync).
///
/// An implementation is bound to one store transaction, so the context it returns and the fetch it records
/// commit or roll back with the decision that used them. `Failure` is the implementation's store error,
/// which this module cannot name.
package protocol PushContextSource {
    /// The store error of the implementation.
    associatedtype Failure: Error

    /// The context for an event of `sender` in `room`, read in the current transaction.
    func context(room: RoomId, sender: UserId) throws(Failure) -> PushEvaluationContext

    /// Records, in the current transaction, a fetch of the state an `undetermined` evaluation lacked
    /// (PN 1.7.6; the ledger re-evaluates when it arrives or after the context grace).
    mutating func enqueueStateFetch(room: RoomId, needs: Set<ContextNeed>) throws(Failure)
}

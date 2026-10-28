package import FabricCore
package import FabricSync

/// How lifting one ban ended (DESIGN 3.18.8, R054).
nonisolated package enum UnbanOutcome: Sendable, Equatable {
    /// The unban is queued on the room's lane (`sync.membership` unban), offline included; the member list shows the
    /// person gone from the banned list once the server's member event arrives.
    case queued
    /// The room's rules refuse it, for this reason (the account's level is below `ban` or `kick`, or the person's level
    /// is the same as the account's or higher); nothing was queued.
    case notPermitted(CapabilityDenial)
    /// It could not be recorded.
    case failed(RoomAdminFailure)
}

/// Lifts bans: Room Settings › Moderation's Unban and the composer's `/unban` (the app role submits
/// `MembershipCommand` unban, DC 12.1).
nonisolated package protocol RoomUnbanning: Sendable {
    /// Lifts the ban of `user` in `room`, with `reason` when one was given.
    func unban(_ user: UserId, in room: RoomId, reason: StatedReason) async -> UnbanOutcome
}

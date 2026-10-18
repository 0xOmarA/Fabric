package import FabricAPI
package import FabricCore

/// The typed reasons ES 1.4.7 words for a guest (DC 9.10): a failed join, a token-less read the server refused, and a
/// leave in a room that stopped allowing guests. FabricUI's copy turns each into its sentence; the reasons are decided
/// here so every surface words them alike.
///
/// ```swift
/// let reason = GuestJoinFailure.classify(failure, guestAccess: .canJoin, joinRule: .letsTheGuestIn, server: server)
/// ```
nonisolated package enum GuestJoinFailure: Sendable, Equatable {
    /// "This room doesn't allow guests." An invite stays listed with Decline.
    case roomDoesNotAllowGuests
    /// "<server> can't reach this room from a guest account."
    case unreachableFromGuest(ServerName)
    /// The sentence a member gets for that refusal (invitation only, a ban).
    case memberRefusal(MemberJoinRefusal)
    /// Not a refusal ES 1.4.7 words for guests: the failure's own wording.
    case other(NetworkFailure)

    /// The reason of `failure` for a guest's join of a room whose guest access and join rule are as the account knows
    /// them when the failure is shown (stored state, a preview, a summary, the directory's `guest_can_join`, an invite's
    /// stripped state), on the guest's `server`. The code alone cannot say why: tuwunel answers `M_FORBIDDEN` both for a
    /// room that does not allow guests and for a room its server is not yet in (EI T6).
    package static func classify(
        _ failure: NetworkFailure, guestAccess: KnownGuestAccess, joinRule: KnownJoinRule, server: ServerName
    ) -> GuestJoinFailure {
        switch failure {
        case .rejected(_, status: 403):
            switch (guestAccess, joinRule) {
            case (.otherOrUnknown, _): return .roomDoesNotAllowGuests
            case (.canJoin, .letsTheGuestIn): return .unreachableFromGuest(server)
            case (.canJoin, .refuses(let refusal)): return .memberRefusal(refusal)
            }
        case .rejected(_, status: 404), .rejected(.unknown, _), .serverUnavailable(status: 502):
            return .unreachableFromGuest(server)
        case .connectivity, .outcomeUnknown, .rateLimited, .serverUnavailable, .authentication, .interactiveAuthRequired, .rejected,
            .protocolViolation, .cancelled, .localFault:
            return .other(failure)
        }
    }
}

/// A room's guest access as the account knows it (DC 9.10).
nonisolated package enum KnownGuestAccess: Sendable, Equatable {
    /// `can_join`.
    case canJoin
    /// `forbidden` or another value, known state without the event, or unknown (an invite's stripped state rarely
    /// carries it).
    case otherOrUnknown
}

/// What a room's known join rule says of a guest's join.
nonisolated package enum KnownJoinRule: Sendable, Equatable {
    /// Public, or the guest holds an invite: the rule lets the guest in.
    case letsTheGuestIn
    /// The rule explains the refusal.
    case refuses(MemberJoinRefusal)
}

/// A refusal a member's join also meets.
nonisolated package enum MemberJoinRefusal: Sendable, Equatable {
    /// Invitation only, without an invite.
    case invitationOnly
    /// The user is banned.
    case banned
}

/// A token-less read a server refused for a guest (ES 1.4.7, 1.2.7): the read's own failure, never a session problem.
nonisolated package enum GuestTokenlessRefusal: Sendable, Equatable {
    /// The directory list: "<server> doesn't show its room directory to guests." with Create Account….
    case directoryHidden(ServerName)
    /// A profile: the card shows what the room's member event holds, without the error.
    case profileFromMemberEvent
    /// A room summary: the preview uses the listed state reads instead.
    case summaryFromState

    /// Whether `failure` is a server's refusal of a read sent without a token (`M_MISSING_TOKEN`, 401 or 403).
    package static func refusesTokenlessRead(_ failure: NetworkFailure) -> Bool {
        switch failure {
        case .rejected(.missingToken, _), .rejected(_, status: 401), .rejected(_, status: 403), .authentication(.notSignedIn): true
        case .connectivity, .outcomeUnknown, .rateLimited, .serverUnavailable, .authentication, .interactiveAuthRequired, .rejected,
            .protocolViolation, .cancelled, .localFault:
            false
        }
    }
}

/// Why a room the account had joined is left, as its line says (ES 1.4.7, DC 9.10).
nonisolated package enum RoomDeparture: Sendable, Equatable {
    /// The account left (its own leave): the member's line.
    case left
    /// Another user removed the account: "<name> removed you", with the reason.
    case removed(by: UserId, reason: UserText?)
    /// A guest's leave the server wrote in the guest's name after the room stopped allowing guests: "This room no longer
    /// allows guests." with Create Account….
    case roomStoppedAllowingGuests

    /// The departure a `leave` this device did not request states: by its sender, for an account of `access`, in a room
    /// whose current guest access is `guestAccess`. A leave another user sent is a removal whatever the guest access.
    package static func of(
        leaveSender: UserId, own: UserId, reason: UserText?, access: TokenAccess, guestAccess: KnownGuestAccess, requestedHere: Bool
    ) -> RoomDeparture {
        guard leaveSender == own else {
            return .removed(by: leaveSender, reason: reason)
        }
        switch (access, guestAccess, requestedHere) {
        case (.guest, .otherOrUnknown, false): return .roomStoppedAllowingGuests
        case (.guest, _, _), (.member, _, _): return .left
        }
    }
}

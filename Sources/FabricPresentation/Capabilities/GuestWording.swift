package import FabricAPI
package import FabricCore
package import FabricSync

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

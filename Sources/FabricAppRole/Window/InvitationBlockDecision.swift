internal import FabricCore
internal import FabricPresentation
internal import FabricSync
internal import FabricUI

/// The server-acknowledged progress of a block-and-decline choice for one invitation.
nonisolated enum InvitationBlockDecision: Equatable {
    /// The block is recorded or being sent. Decline has not started.
    case blocking(UserId)
    /// The block is still being sent `InvitationBlockDecision.slowAfter` after the press, the server not having taken it
    /// (V3N-9: a server answering 500 left "Blocking…" with nothing to do): the bar says it is taking longer and that
    /// Fabric keeps trying, never that the server has not answered, which an error answer would belie (N28M-10), and
    /// offers Decline Without Blocking while the block goes on.
    case blockingSlowly(UserId)
    /// The block did not take effect. The invitation still has both choices.
    case blockRefused(UserId, RoomAdminFailure)
    /// The invitation is being declined, with the block already decided separately.
    case declining(UserId, blocked: Bool)
    /// Only the decline failed. Retrying it does not send another block.
    case declineRefused(UserId, blocked: Bool, DepartureRefusal)

    /// How long a block waits for the server before the bar says it has not answered and offers to decline without it.
    static let slowAfter: Duration = .seconds(8)

    /// The invitation and its native menu use the same retry labels.
    static let retryBlockTitle = "Try Again"
    /// Explicitly leaves the sender unblocked.
    static let declineWithoutBlockingTitle = "Decline Without Blocking"
    /// Repeats only the outstanding decline after a split outcome.
    static let retryDeclineTitle = "Retry Decline"

    /// The account which sent this specific invitation.
    var inviter: UserId {
        switch self {
        case .blocking(let user), .blockingSlowly(let user), .blockRefused(let user, _), .declining(let user, _), .declineRefused(let user, _, _): user
        }
    }

    /// The next server command is in flight or waiting for confirmation from sync.
    var pending: Bool {
        switch self {
        case .blocking, .blockingSlowly, .declining: true
        case .blockRefused, .declineRefused: false
        }
    }

    /// The reason supplies the account ID and the outcome of each attempted command.
    @MainActor var sentence: String {
        let identifier = inviter.rawValue
        switch self {
        case .blocking: return "Blocking \(identifier)…"
        case .blockingSlowly: return "Blocking \(identifier)… This is taking longer than usual. Fabric keeps trying."
        case .blockRefused(_, let refusal):
            return "Couldn’t block \(identifier). The invitation is still open. \(RoomAdminCopy.failure(refusal))"
        case .declining(_, let blocked):
            return blocked ? "Blocked \(identifier). Declining the invitation…" : "Declining the invitation without blocking \(identifier)…"
        case .declineRefused(_, let blocked, let refusal):
            let result = blocked ? "Blocked \(identifier)." : "\(identifier) isn’t blocked."
            return "\(result) \(AppCopy.departureRefused(refusal, of: .decline))"
        }
    }
}

/// Which invitation a block decision belongs to.
extension InviteStanding {
    /// Refuses to show an old decision under a newer invitation from a different person.
    nonisolated func belongsTo(_ user: UserId) -> Bool {
        switch self {
        case .open(let party?): party.inviter.user == user
        case .open(nil), .acceptRefused: true
        }
    }
}

/// One invitation's own status in a batch, independent of the other invitations' outcomes.
nonisolated enum BulkInvitationDecline: Equatable {
    /// The current departure has not been confirmed.
    case pending
    /// The original invitation remains after a failed departure.
    case refused(DepartureRefusal)

    /// Shares the same state with the sidebar's row.
    var rowStatus: InvitationDeclineStatus {
        switch self {
        case .pending: .pending
        case .refused: .refused
        }
    }

    /// Leaves the invited room visible and shows the reason in the existing standing strip.
    @MainActor func content(replacing invited: StandingBarContent) -> StandingBarContent {
        switch self {
        case .pending:
            StandingBarContent(line: "Declining the invitation…", buttons: [], pending: true)
        case .refused(let reason):
            StandingBarContent(line: AppCopy.departureRefused(reason, of: .decline),
                               buttons: reason == .serverNoticeRoom ? invited.buttons.subtracting([.decline, .block]) : invited.buttons,
                               refusal: true)
        }
    }
}

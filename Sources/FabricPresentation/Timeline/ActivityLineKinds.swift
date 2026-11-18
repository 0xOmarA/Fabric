package import FabricCore
package import FabricSync

/// Which kind of activity line a row of the message list is (DESIGN 3.8.8.1), so a conversation's choices can hide it.
///
/// ```swift
/// ActivityLineKind.of(item.content, account: me)   // .joinsAndLeaves for Bob's join, nil for the account's own
/// ```
nonisolated extension ActivityLineKind {
    /// The kind of activity line `content` is, for a list read by `account` (DESIGN 3.8.8.1; edge and surface 1.8.5);
    /// nil for a row no choice ever hides (3.8.8.2): anything that happened to the account's user, anything about
    /// encryption and trust (turning encryption on, a verification line, a waiting, undecryptable or unverified row), the
    /// creation row and the conversation being replaced, calls, a deleted message that roots a thread (its replies bar
    /// leads to them), and everything that is not an activity line at all (messages, media, polls, locations, own
    /// messages on their way, gaps, the start of history, day pills, the New line).
    ///
    /// Every case is listed without a default, so a new kind of row has to say here whether it is an activity line.
    package static func of(_ content: TimelineItemContent, account: UserId) -> ActivityLineKind? {
        switch content {
        case .stateChange(let change):
            of(change.change, account: account)
        case .redacted(let header):
            if case .root = header.thread { nil } else { .deletedMessages }
        case .unsupported:
            .unsupported
        case .message, .media, .location, .poll, .call, .verificationRequest, .collapsedRun, .awaitingDecryption, .undecryptable,
            .fromUnverifiedDevice, .gap, .windowEdge, .boundary, .daySeparator, .readMarker, .outgoing:
            nil
        }
    }

    /// The kind of a state change line read by `account`.
    static func of(_ change: StateChange, account: UserId) -> ActivityLineKind? {
        switch change {
        case .membership(let membership):
            guard membership.subject != account else {
                return nil
            }
            return of(membership.kind)
        case .thirdPartyInvite, .thirdPartyInviteRevoked:
            return .joinsAndLeaves
        case .policyRule:
            return .removalsAndBans
        case .roomName, .topic, .avatar, .joinRules, .historyVisibility, .powerLevels, .canonicalAlias, .serverACL, .policyServer:
            return .conversationChanges
        case .pinnedEvents:
            return .pins
        case .encryptionEnabled, .created, .tombstone:
            return nil
        }
    }

    /// The kind of a membership line about someone other than the account's user.
    static func of(_ membership: MembershipChangeKind) -> ActivityLineKind {
        switch membership {
        case .joined, .left, .invited, .declinedInvite, .inviteWithdrawn, .knocked, .knockedAgain, .knockAccepted, .knockWithdrawn, .knockDeclined,
            .thirdPartyInviteBound, .other:
            .joinsAndLeaves
        case .profileChanged:
            .profileChanges
        case .kicked, .banned, .kickedAndBanned, .unbanned:
            .removalsAndBans
        }
    }
}

/// Whether a conversation's choices leave a row of its message list out (DESIGN 3.8.8.7).
///
/// ```swift
/// visibility.hides(item.content, account: me)   // true for Bob's join while joins and leaves are hidden
/// ```
nonisolated extension ActivityLineVisibility {
    /// Whether `content`, read by `account`, is a line this visibility leaves out: its kind is hidden. A line with no
    /// kind is never left out.
    package func hides(_ content: TimelineItemContent, account: UserId) -> Bool {
        guard !hidden.isEmpty, let kind = ActivityLineKind.of(content, account: account) else {
            return false
        }
        return hidden.contains(kind)
    }

    /// What Show Joins and Leaves turned off left out before activity lines (3.8.2): joins, leaves, invitations and
    /// profile changes. The conversation's switch maps onto this until the choices replace it.
    package static let joinsAndLeavesOff = ActivityLineVisibility(hidden: [.joinsAndLeaves, .profileChanges])
}

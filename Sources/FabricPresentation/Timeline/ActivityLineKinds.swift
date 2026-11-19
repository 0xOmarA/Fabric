package import FabricCore
package import FabricSync

/// Which kind of activity line a row of the message list is (DESIGN 3.8.8.1), so a conversation's choices can hide it.
///
/// ```swift
/// ActivityLines.kind(of: item.content, account: me)   // .joinsAndLeaves for any join
/// ```
/// The lookups are members of a type of this module, not extensions of FabricSync's `ActivityLineKind` and
/// `ActivityLineVisibility`: an extension of another module's type makes every declaration edit here recompile every
/// file that uses that type.
nonisolated package enum ActivityLines {
    /// The kind of activity line `content` is, for a list read by `account` (DESIGN 3.8.8.1; edge and surface 1.8.5);
    /// nil for a row no choice ever hides (3.8.8.2): incoming membership notices about the account, anything about
    /// encryption and trust (turning encryption on, a verification line, a waiting, undecryptable or unverified row), the
    /// creation row and the conversation being replaced, calls, a deleted message that roots a thread (its replies bar
    /// leads to them), and everything that is not an activity line at all (messages, media, polls, locations, own
    /// messages on their way, gaps, the start of history, day pills, the New line).
    ///
    /// Every case is listed without a default, so a new kind of row has to say here whether it is an activity line.
    package static func kind(of content: TimelineItemContent, account: UserId) -> ActivityLineKind? {
        switch content {
        case .stateChange(let change):
            kind(of: change.change, sender: change.header.sender, account: account)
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
    static func kind(of change: StateChange, sender: UserId, account: UserId) -> ActivityLineKind? {
        switch change {
        case .membership(let membership):
            if membership.subject == account, sender != account {
                switch membership.kind {
                case .joined, .left, .profileChanged: break
                default: return nil
                }
            }
            return kind(of: membership.kind)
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

    /// The kind of a membership line that can be hidden.
    static func kind(of membership: MembershipChangeKind) -> ActivityLineKind {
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
/// ActivityLines.hides(item.content, account: me, under: visibility)   // true for Bob's join while joins and leaves are hidden
/// ```
nonisolated extension ActivityLines {
    /// Whether `content`, read by `account`, is a line `visibility` leaves out: its kind is hidden. A line with no kind
    /// is never left out.
    package static func hides(_ content: TimelineItemContent, account: UserId, under visibility: ActivityLineVisibility) -> Bool {
        guard !visibility.hidden.isEmpty, let kind = Self.kind(of: content, account: account) else {
            return false
        }
        return visibility.hidden.contains(kind)
    }
}

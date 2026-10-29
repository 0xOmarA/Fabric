/// Which variant of DC's work an owner composes (DC 9.10): chosen once from the account's access by the runtime's
/// `AccessProfile` (PN 1.3.7), and turned here into the variant of each kind, handler and engine part, so no running
/// step checks the access.
///
/// ```swift
/// let pipeline = SendPipeline(context: context, profile: .guest)
/// ```
package enum DataCoreProfile: Sendable, Equatable {
    /// A full account: every operation of DC 12.
    case member
    /// A guest: only operations `guest_access.md` lists (DC 9.10).
    case guest

    /// How membership changes are sent.
    package var membership: MembershipRoute {
        switch self {
        case .member: .member
        case .guest: .guest
        }
    }

    /// How redactions are sent.
    package var redaction: RedactionRoute {
        switch self {
        case .member: .redactEndpoint
        case .guest: .sendEvent
        }
    }

    /// How an accepted direct invite stays direct.
    package var directAcceptance: DirectAcceptance {
        switch self {
        case .member: .listedInAccountData
        case .guest: .heldLocally
        }
    }

    /// Whether the own markers are published.
    package var markers: MarkerPublication {
        switch self {
        case .member: .published
        case .guest: .heldLocally
        }
    }

    /// Whether typing and the explicit presence status are published.
    package var ephemeral: EphemeralPublication {
        switch self {
        case .member: .published
        case .guest: .dropped
        }
    }

    /// Whether an invite to an encrypted room shares the room's history first (EI 1.30, D7): a guest's invite carries no
    /// history bundle (D15, EI 1.36).
    package var inviteHistory: InviteHistorySharing {
        switch self {
        case .member: .bundleBeforeInvite
        case .guest: .noBundle
        }
    }

    /// Whether a send records its emoji in `m.recent_emoji`.
    package var recentEmoji: RecentEmojiRecord {
        switch self {
        case .member: .recorded
        case .guest: .notRecorded
        }
    }

    /// What a tombstone's settings migration carries.
    package var settingsCarry: SettingsCarry {
        switch self {
        case .member: .sharedDocuments
        case .guest: .heldDirectChats
        }
    }

    /// How rooms absent from a continuity loss's skeleton are settled.
    package var absentRooms: AbsentRoomReconciliation {
        switch self {
        case .member: .joinedRoomsList
        case .guest: .ownMemberState
        }
    }

    /// How thread gaps are filled and the thread list is read.
    package var threads: ThreadRoute {
        switch self {
        case .member: .relations
        case .guest: .roomMessages
        }
    }
}

/// Whether a send's emoji are recorded in `m.recent_emoji` (DC 13; a guest writes no account data, DC 9.10).
package enum RecentEmojiRecord: Sendable, Equatable {
    /// Each send queues its emoji uses: a full account.
    case recorded
    /// Nothing is queued: a guest.
    case notRecorded
}

/// Whether an invite shares the room's encrypted history with the invitee (EI 1.30, D7, D15; spec "Sharing room keys
/// for past messages").
package enum InviteHistorySharing: Sendable, Equatable {
    /// The invite of an encrypted room whose history may be shared depends (`mustAttemptFirst`) on an `e2ee.shareHistory`
    /// created with it: a full account.
    case bundleBeforeInvite
    /// No share is created: a guest.
    case noBundle
}

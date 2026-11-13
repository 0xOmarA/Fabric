package import FabricStore

/// Where one notification candidate stands (PN 1.7.2; persisted as `notify_candidate.state` with its
/// `presentation` and `reason` columns, which the table's `CHECK`s tie to the cases).
///
/// Open states (`awaitingDecryption` to `summarised`) can still change; `withdrawn` and `suppressed` are
/// terminal. A user dismissing a notification never changes its candidate: the event is still unread and
/// counted, and the dismissal lives on the presented row (PN 1.7.2).
package enum CandidateState: Sendable, Equatable {
    /// Undecryptable live candidate within its decryption grace, or one whose envelope decision was silent.
    case awaitingDecryption
    /// Evaluation was undetermined, and a context fetch is enqueued; or a decrypted message reads as
    /// `notCrossSigned` while its sender's device list waits for a query (PN 1.7.6): a live one, or a catch-up one
    /// holding the individual present its ranking granted.
    case awaitingContext
    /// Catch-up candidate placed by a sync segment that does not advance the position; the position-advancing
    /// segment of a response from the same position decides it (PN 1.7.5).
    case pendingCatchUp
    /// An undecryptable event whose envelope decision notifies, shown as a placeholder; or one whose event decrypted
    /// while its update waits for the sender's device list (PN 1.7.6).
    case placeholderShown
    /// Shown as its own notification (or as a ring for call invites).
    case shown(Presentation)
    /// Counted in its room's summary notification.
    case summarised
    /// Was shown or summarised, then withdrawn.
    case withdrawn(WithdrawalReason)
    /// Never shown.
    case suppressed(SuppressionReason)

    /// Whether the candidate can still change (the partial index `notify_candidate_open` covers these).
    package var isOpen: Bool {
        switch self {
        case .awaitingDecryption, .awaitingContext, .pendingCatchUp, .placeholderShown, .shown, .summarised: true
        case .withdrawn, .suppressed: false
        }
    }

    /// Whether the candidate is visible in some form (its own notification, a placeholder or a summary entry).
    package var isVisible: Bool {
        switch self {
        case .placeholderShown, .shown, .summarised: true
        case .awaitingDecryption, .awaitingContext, .pendingCatchUp, .withdrawn, .suppressed: false
        }
    }
}

/// How a shown candidate is presented (persisted as `notify_candidate.presentation`).
package enum Presentation: Int64, PersistedCode, CaseIterable, Sendable {
    /// Its own notification.
    case individual = 1
    /// A content-free placeholder for an undecryptable event.
    case placeholder = 2
    /// Part of the room summary.
    case summarised = 3
    /// An incoming-call ring (PN 1.9).
    case ring = 4
}

/// Why a candidate was never shown.
package enum SuppressionReason: Int64, PersistedCode, CaseIterable, Sendable {
    /// The app showed this room and thread at its live edge to an attentive user when it arrived.
    case focused = 1
    /// The user's receipt, read marker or own later event covered it before it was shown.
    case readBeforeShown = 2
    /// Redacted before it was shown.
    case redactedBeforeShown = 3
    /// Catch-up arrival older than `notifyMaxAge`.
    case tooOld = 4
    /// "Notifications on this Mac" was off.
    case deviceDeliveryOff = 5
    /// Decrypted, and the decrypted event does not notify.
    case silentAfterDecryption = 6
    /// A live candidate never decrypted and pushed out by the per-room pending cap.
    case expiredUndecrypted = 7
    /// The user left the room or ignored the sender first.
    case notApplicable = 8
    /// First placed by a page the user paginated while that room was shown (PN 1.7.9).
    case viewedInTimeline = 9
    /// An in-room verification request addressed to the user: its alert is the one notification for it.
    case representedByAlert = 10
    /// The push decision is silent (no rule notifies, or a matching rule has no `notify`). PN 1.7.2 drops such
    /// events without a row; recording them makes PN 1.7.11's audit exact ("every event placed in main after
    /// the horizon has exactly one candidate row", attack R1-IC-01), change record CR-W7-6.
    case silentByRules = 11
    /// An `m.server_notice` message in a room without the `m.server_notice` tag: clients must ignore it (spec
    /// `server_notices.md`, DC 9.9), so a notice any member of another room sends never notifies; the row keeps
    /// PN 1.7.11's one-row audit exact (CR-W7-14).
    case serverNoticeOutsideNoticeRoom = 12
    /// First placed by the refetch after the user stopped ignoring its sender (`sync.unignoreRefetch`): the server
    /// withheld it while the sender was ignored, so it is old news when it arrives and is never presented.
    case missedWhileIgnored = 13
}

/// Why a shown candidate was withdrawn.
package enum WithdrawalReason: Int64, PersistedCode, CaseIterable, Sendable {
    /// An own `m.read` or `m.read.private` receipt from any device covers it.
    case receipt = 1
    /// `m.fully_read` moved past it.
    case readMarker = 2
    /// The user sent a later event in the same thread (implicit receipt).
    case ownLaterEvent = 3
    /// Redacted.
    case redacted = 4
    /// The user left, was kicked or banned, or the invite ended.
    case membershipEnded = 5
    /// The sender became ignored.
    case senderIgnored = 6
    /// A placeholder whose decrypted event does not notify.
    case silentAfterDecryption = 7
    /// An invite that became hidden (DC 9.2's `InviteVisibility`): the user now ignores the inviter, or
    /// `m.invite_permission_config` now blocks invitations.
    case inviteHidden = 8
}

/// The stored columns of a candidate state and their decoding.
extension CandidateState {
    /// The `state` code.
    var code: Int64 {
        switch self {
        case .awaitingDecryption: 1
        case .awaitingContext: 2
        case .pendingCatchUp: 3
        case .placeholderShown: 4
        case .shown: 5
        case .summarised: 6
        case .withdrawn: 7
        case .suppressed: 8
        }
    }

    /// The `presentation` column: present exactly for the shown states.
    var presentationColumn: Presentation? {
        switch self {
        case .placeholderShown: .placeholder
        case .shown(let presentation): presentation
        case .summarised: .summarised
        case .awaitingDecryption, .awaitingContext, .pendingCatchUp, .withdrawn, .suppressed: nil
        }
    }

    /// The `reason` column: present exactly for the terminal states.
    var reasonColumn: Int64? {
        switch self {
        case .withdrawn(let reason): reason.rawValue
        case .suppressed(let reason): reason.rawValue
        case .awaitingDecryption, .awaitingContext, .pendingCatchUp, .placeholderShown, .shown, .summarised: nil
        }
    }

    /// Decodes the three columns; any combination the `CHECK`s should have refused is `corruptRow`.
    init(code: Int64, presentation: Int64?, reason: Int64?) throws(StoreFailure) {
        let corrupt = StoreFailure.corruptRow(RowLocation(module: .notify, column: "notify_candidate.state", defect: .unknownCode(code)))
        switch (code, presentation, reason) {
        case (1, nil, nil): self = .awaitingDecryption
        case (2, nil, nil): self = .awaitingContext
        case (3, nil, nil): self = .pendingCatchUp
        case (4, Presentation.placeholder.rawValue?, nil): self = .placeholderShown
        case (5, let shown?, nil):
            guard let presentation = Presentation(rawValue: shown), presentation != .summarised, presentation != .placeholder else {
                throw corrupt
            }
            self = .shown(presentation)
        case (6, Presentation.summarised.rawValue?, nil): self = .summarised
        case (7, nil, let withdrawn?):
            guard let reason = WithdrawalReason(rawValue: withdrawn) else {
                throw corrupt
            }
            self = .withdrawn(reason)
        case (8, nil, let suppressed?):
            guard let reason = SuppressionReason(rawValue: suppressed) else {
                throw corrupt
            }
            self = .suppressed(reason)
        default:
            throw corrupt
        }
    }
}

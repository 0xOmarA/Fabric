package import FabricCore
internal import FabricE2EE
internal import FabricStore
internal import FabricSync

/// The transcript's grouping rules (DESIGN C40, D46).
nonisolated package enum TranscriptRules {
    /// A run groups one sender's messages sent less than this apart.
    package static let runInterval: Duration = .seconds(300)
}

/// Where a row sits in its sender's run (DESIGN C40): the first row of a run shows the avatar and the name row with
/// the time; a continuation shows its body only.
nonisolated package enum RunPosition: Sendable, Hashable {
    /// The first row of a run, or a row that is not a message.
    case first
    /// A later message of the same run.
    case continuation
}

/// The account's user and its label in the room, which an echo row starting a run shows in its name row and avatar, so
/// the row keeps its name and colour when the placed event replaces it.
nonisolated package struct OwnSender: Sendable, Hashable {
    package let user: UserId
    /// The account's label in the room.
    package let label: SenderLabel
    /// The account's picture in the room, which its echoes' avatars show (C28).
    package let avatar: MxcUri?

    package init(user: UserId, label: SenderLabel, avatar: MxcUri? = nil) {
        self.user = user
        self.label = label
        self.avatar = avatar
    }
}

/// What a row's place among its neighbours decides: its run position and, for an echo, the account's own label.
/// Presentation derives it from the whole list, so a change of neighbour changes the row and the table reconfigures it.
/// No row carries a status line: like Slack, a message shows nothing under it once it is sent or read, and its delivery
/// and readers live in its More actions menu (owner 2026-11-08).
nonisolated package struct RowPlacement: Sendable, Hashable {
    package var run: RunPosition = .first
    /// Avoid repeating the same sending label on each line of a batch.
    package var followsPendingText = false
    /// The account's label for an echo row, when the window holds one of its events.
    package var ownSender: OwnSender?

    /// A first row.
    package init(run: RunPosition = .first, ownSender: OwnSender? = nil) {
        self.run = run
        self.ownSender = ownSender
    }
}

/// Groups a list of rows into runs (DESIGN C40): consecutive messages from one sender (by user ID), each sent less than
/// `interval` after the previous one, with nothing between them. Day dividers, the New line, system rows, gaps and every
/// other non-message row break a run; so do a rich reply, a message whose authenticity draws a shield (3.8.1) and a
/// pinned message, whose "Pinned by" line heads its own name row, which always start one. An echo runs by the instant the timeline first showed
/// it, which stands in for its `origin_server_ts`, so it groups as its placed event will.
///
/// ```swift
/// let rows = TranscriptRuns.placed(model.rows)
/// rows[3].placement.run      // .continuation when row 2 is the same sender's message 40 s earlier
/// ```
nonisolated package enum TranscriptRuns {
    /// `rows` with each row's placement set; echoes name `own`, or the account as its newest event in `rows` names it.
    package static func placed(_ rows: [TimelineItem], own: OwnSender? = nil, interval: Duration = TranscriptRules.runInterval) -> [TimelineItem] {
        let own = own ?? ownSender(in: rows)
        var previous: RunMember?
        var pendingText = false
        var result = rows
        for index in result.indices {
            let member = RunMember(result[index])
            var placement = RowPlacement()
            if let member, let previous, member.continues(previous, interval: interval) {
                placement.run = .continuation
            }
            if case .outgoing(let echo) = result[index].content {
                placement.ownSender = own
                let ordinary = echo.pendingLook == .shown && echo.kind == .message && echo.media == nil &&
                    (echo.phase == .sending || echo.phase == .queued) && (echo.queue == .waiting || echo.queue == .running)
                placement.followsPendingText = placement.run == .continuation && pendingText && ordinary
                pendingText = ordinary
            } else {
                pendingText = false
            }
            result[index].placement = placement
            previous = member
        }
        return result
    }

    /// The account's user and label from its newest placed event in `rows`, for a list read without the window's own
    /// label.
    private static func ownSender(in rows: [TimelineItem]) -> OwnSender? {
        for item in rows.reversed() {
            if let header = TimelineBuilder.header(of: item.content), header.authorship == .own {
                return OwnSender(user: header.sender, label: header.senderLabel, avatar: header.senderAvatar)
            }
        }
        return nil
    }
}

/// A row as a candidate member of a run: who sent it, when, and whether it must start a run.
nonisolated private struct RunMember {
    /// Who sent a run member.
    enum Sender: Equatable {
        /// The account, by an echo or an own event.
        case own
        /// Another member, by user ID.
        case user(UserId)
    }

    /// Who sent it.
    let sender: Sender
    /// `origin_server_ts`; for an echo the instant the timeline first showed it, nil when unknown.
    let timestamp: ServerInstant?
    /// Whether it starts a run whatever precedes it.
    let startsRun: Bool
    let isLocal: Bool

    /// The run member of `item`, or nil when the row is not a message and so breaks any run.
    init?(_ item: TimelineItem) {
        switch item.content {
        case .outgoing(let echo):
            sender = .own
            isLocal = true
            timestamp = echo.stamp?.instant
            startsRun = false
        case .message, .media, .location, .poll, .awaitingDecryption, .undecryptable, .unsupported, .fromUnverifiedDevice:
            guard let header = TimelineBuilder.header(of: item.content) else {
                return nil
            }
            sender = header.authorship == .own ? .own : .user(header.sender)
            isLocal = false
            timestamp = header.timestamp
            startsRun = Self.drawsShield(header.authenticity) || item.content.reply != .none || header.pinned.isPinned
        case .call, .verificationRequest, .stateChange, .collapsedRun, .redacted, .gap, .windowEdge, .boundary, .daySeparator, .readMarker:
            return nil
        }
    }

    /// Whether this member continues a run whose previous member is `previous`: same sender, less than `interval` later.
    /// A member whose time is unknown starts a run, since nothing shows it belongs to the one above.
    func continues(_ previous: RunMember, interval: Duration) -> Bool {
        guard !startsRun, sender == previous.sender, let timestamp, let earlier = previous.timestamp else {
            return false
        }
        // Stored times come from servers: two at opposite ends of `Int64` must not trap (hostile-input audit).
        let (apart, overflow) = timestamp.milliseconds.subtractingReportingOverflow(earlier.milliseconds)
        let limit = interval.components.seconds * 1_000
        // At the boundary between a confirmed message and an outgoing one, server receipt
        // can be later than the next local send. Their order in the room has not changed.
        if isLocal && !previous.isLocal {
            return !overflow && apart.magnitude < limit
        }
        return !overflow && apart >= 0 && apart < limit
    }

    /// Whether an authenticity draws the name row's shield (3.8.3): every case but the trusted ones and shared
    /// history, which is a system row's.
    private static func drawsShield(_ mark: AuthenticityMark) -> Bool {
        switch mark {
        case .sentInClear: true
        case .notEncrypted, .decrypted(.verified), .decrypted(.sharedByInviter): false
        case .decrypted(.crossSignedUnverifiedUser), .decrypted(.identitylessDevice), .decrypted(.notCrossSigned), .decrypted(.unauthenticatedSource), .decrypted(.deletedDevice),
            .decrypted(.otherUsersDevice), .decrypted(.senderIdentityChanged):
            true
        }
    }
}

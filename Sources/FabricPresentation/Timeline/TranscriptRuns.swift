package import FabricCore
internal import FabricE2EE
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

/// Whether a row carries the status line [C48]: the newest own message reserves it whatever it says, so its changes
/// never re-lay out rows (PERF-15).
nonisolated package enum StatusLineSlot: Sendable, Hashable {
    /// No status line.
    case none
    /// The row is the newest own message and reserves the line.
    case reserved
}

/// The account's user and its label in the room, which an echo row starting a run shows in its name row and avatar, so
/// the row keeps its name and colour when the placed event replaces it.
nonisolated package struct OwnSender: Sendable, Hashable {
    /// The account's user ID.
    package let user: UserId
    /// The account's label in the room.
    package let label: SenderLabel

    /// A sender from its parts.
    package init(user: UserId, label: SenderLabel) {
        self.user = user
        self.label = label
    }
}

/// Whether a list's newest own message reserves the status line [C48]: only a window that reaches the live end holds
/// the account's newest own message, so a window of older history (a permalink, a search hit, Jump to Date) reserves
/// none, and no row of it moves its slot or shows "Delivered" for a message others have read since.
nonisolated package enum StatusLinePlacement: Sendable, Hashable {
    /// The newest own message in the list reserves the line.
    case newestOwn
    /// No row reserves it.
    case none
}

/// What a row's place among its neighbours decides: its run position, the status line slot and, for an echo, the
/// account's own label. Presentation derives it from the whole list, so a change of neighbour changes the row and the
/// table reconfigures it.
nonisolated package struct RowPlacement: Sendable, Hashable {
    /// The row's run position.
    package var run: RunPosition = .first
    /// Whether the row reserves the status line.
    package var statusLine: StatusLineSlot = .none
    /// The account's label for an echo row, when the window holds one of its events.
    package var ownSender: OwnSender?

    /// A first row without a status line.
    package init(run: RunPosition = .first, statusLine: StatusLineSlot = .none, ownSender: OwnSender? = nil) {
        self.run = run
        self.statusLine = statusLine
        self.ownSender = ownSender
    }
}

/// Groups a list of rows into runs (DESIGN C40): consecutive messages from one sender (by user ID), each sent less than
/// `interval` after the previous one, with nothing between them. Day dividers, the New line, system rows, gaps and every
/// other non-message row break a run; so do a rich reply, a message whose authenticity draws a shield (3.8.1) and a
/// message that draws the highlight badge, which always start one. An echo runs by the instant the timeline first showed it, which stands in for its
/// `origin_server_ts`, so it groups as its placed event will. In a list that reaches the live end, the newest own
/// message reserves the status line [C48].
///
/// ```swift
/// let rows = TranscriptRuns.placed(model.rows)
/// rows[3].placement.run      // .continuation when row 2 is the same sender's message 40 s earlier
/// ```
nonisolated package enum TranscriptRuns {
    /// `rows` with each row's placement set; echoes name `own`, or the account as its newest event in `rows` names it.
    package static func placed(
        _ rows: [TimelineItem], own: OwnSender? = nil, statusLine: StatusLinePlacement = .newestOwn, interval: Duration = TranscriptRules.runInterval
    ) -> [TimelineItem] {
        let own = own ?? ownSender(in: rows)
        let newestOwn = statusLine == .newestOwn ? rows.lastIndex(where: isOwnMessage) : nil
        var previous: RunMember?
        var result = rows
        for index in result.indices {
            let member = RunMember(result[index])
            var placement = RowPlacement()
            if let member, let previous, member.continues(previous, interval: interval) {
                placement.run = .continuation
            }
            if index == newestOwn {
                placement.statusLine = .reserved
            }
            if case .outgoing = result[index].content {
                placement.ownSender = own
            }
            result[index].placement = placement
            previous = member
        }
        return result
    }

    /// Whether `item` is a message the account sent: an echo, or a placed message whose header says so.
    static func isOwnMessage(_ item: TimelineItem) -> Bool {
        RunMember(item).map { $0.sender == .own } ?? false
    }

    /// The account's user and label from its newest placed event in `rows`, for a list read without the window's own
    /// label.
    private static func ownSender(in rows: [TimelineItem]) -> OwnSender? {
        for item in rows.reversed() {
            if let header = TimelineBuilder.header(of: item.content), header.authorship == .own {
                return OwnSender(user: header.sender, label: header.senderLabel)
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

    /// The run member of `item`, or nil when the row is not a message and so breaks any run.
    init?(_ item: TimelineItem) {
        switch item.content {
        case .outgoing(let echo):
            sender = .own
            timestamp = echo.stamp?.instant
            startsRun = false
        case .message, .media, .location, .poll, .awaitingDecryption, .undecryptable, .unsupported:
            guard let header = TimelineBuilder.header(of: item.content) else {
                return nil
            }
            sender = header.authorship == .own ? .own : .user(header.sender)
            timestamp = header.timestamp
            startsRun = Self.drawsShield(header.authenticity) || item.content.reply != .none || Self.drawsBadge(item.content)
        case .call, .verificationRequest, .stateChange, .collapsedRun, .redacted, .gap, .boundary, .daySeparator, .readMarker:
            return nil
        }
    }

    /// Whether this member continues a run whose previous member is `previous`: same sender, less than `interval` later.
    /// A member whose time is unknown starts a run, since nothing shows it belongs to the one above.
    func continues(_ previous: RunMember, interval: Duration) -> Bool {
        guard !startsRun, sender == previous.sender, let timestamp, let earlier = previous.timestamp else {
            return false
        }
        let apart = timestamp.milliseconds - earlier.milliseconds
        let limit = interval.components.seconds * 1_000
        return apart >= 0 && apart < limit
    }

    /// Whether `content`'s name row draws the highlight badge (`MentionsOfYou.badge`), which needs the name row.
    private static func drawsBadge(_ content: TimelineItemContent) -> Bool {
        switch content {
        case .message(let message): message.header.authorship == .others && message.mentionsOfYou.badge == .shown
        case .media(let media): media.header.authorship == .others && media.mentionsOfYou.badge == .shown
        default: false
        }
    }

    /// Whether an authenticity draws the name row's shield (3.8.3): every case but the trusted ones and shared
    /// history, which is a system row's.
    private static func drawsShield(_ mark: AuthenticityMark) -> Bool {
        switch mark {
        case .notEncrypted, .decrypted(.verified), .decrypted(.crossSignedUnverifiedUser), .decrypted(.sharedByInviter): false
        case .decrypted(.identitylessDevice), .decrypted(.notCrossSigned), .decrypted(.unauthenticatedSource), .decrypted(.deletedDevice),
            .decrypted(.otherUsersDevice), .decrypted(.senderIdentityChanged):
            true
        }
    }
}

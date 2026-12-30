package import FabricPresentation

/// The jump pills that point up the transcript (DESIGN C62): unread messages above the visible rows ("N new messages",
/// which scrolls to the New line) and highlighted messages the account has not seen above them ("@ N", which jumps to
/// the nearest). The "new below" pill counts arrivals itself.
nonisolated package struct AbovePills: Equatable {
    /// The unread messages after the New line while one of them lies above the visible rows and the New line was not
    /// reached; nil hides the pill, also when the New line is just off the top but every unread message is on screen.
    package var unread: Int?
    /// The rows of highlighted messages after the New line that lie above the visible rows and were never visible,
    /// oldest first, so the last is the nearest.
    package var mentions: [TimelineRowID]

    /// No pill.
    package static let none = AbovePills(unread: nil, mentions: [])
}

/// What the transcript remembers for its up-pointing jump pills while one timeline is shown: whether the reader reached
/// the New line, and which highlighted messages were visible, so a pill never points at what was seen.
///
/// ```swift
/// var tracker = JumpPillTracker()
/// let pills = tracker.update(rows: displayed, visible: 40..<52)
/// pills.unread      // 12 while the New line is above row 40
/// ```
nonisolated package struct JumpPillTracker: Equatable {
    /// Whether the New line was visible or jumped to.
    private(set) var reachedNewLine = false
    /// The highlighted rows that were visible.
    private(set) var seen: Set<TimelineRowID> = []

    /// A tracker of a timeline just shown.
    package init() {}

    /// The pills over `rows` while `visible` (positions in `rows`) is on screen; visible highlighted rows and a visible
    /// New line count as seen from now on. The unread jump may have a taller
    /// viewport than the one the reader can currently see.
    package mutating func update(rows: [TimelineItem], visible: Range<Int>, unreadTop: Int? = nil) -> AbovePills {
        guard let marker = rows.firstIndex(where: { $0.content == .readMarker }) else {
            return .none
        }
        if visible.contains(marker) {
            reachedNewLine = true
        }
        for index in visible where rows.indices.contains(index) && Self.highlighted(rows[index]) {
            seen.insert(rows[index].id)
        }
        let above = (marker + 1)..<min(max(visible.lowerBound, marker + 1), rows.count)
        let unread: Int?
        if !reachedNewLine, let first = rows[above].firstIndex(where: Self.unreadMessage), first < (unreadTop ?? visible.lowerBound) {
            unread = rows[first...].count(where: Self.unreadMessage)
        } else {
            unread = nil
        }
        let mentions = above.filter { Self.highlighted(rows[$0]) && !seen.contains(rows[$0].id) }
        return AbovePills(unread: unread, mentions: mentions.map { rows[$0].id })
    }

    /// The reader jumped to the New line.
    package mutating func reachNewLine() {
        reachedNewLine = true
    }

    /// The reader jumped to the highlighted message of `row`.
    package mutating func see(_ row: TimelineRowID) {
        seen.insert(row)
    }

    /// Whether `item` is someone else's message the push rules highlighted (DESIGN 3.8.2).
    private static func highlighted(_ item: TimelineItem) -> Bool {
        guard case .message(let message) = item.content else {
            return false
        }
        return message.header.authorship == .others && message.mentionsOfYou.highlight == .highlighted
    }

    /// Whether `item` is someone else's message (text, media, a poll, a location or one not decrypted yet), which counts
    /// as unread after the New line; state changes and calls do not.
    private static func unreadMessage(_ item: TimelineItem) -> Bool {
        switch item.content {
        case .message, .media, .location, .poll, .awaitingDecryption, .undecryptable, .fromUnverifiedDevice:
            TimelineRowHeader.header(of: item.content)?.authorship == .others
        case .call, .stateChange, .verificationRequest, .redacted, .unsupported, .collapsedRun, .gap, .windowEdge, .boundary, .daySeparator, .readMarker, .outgoing:
            false
        }
    }
}

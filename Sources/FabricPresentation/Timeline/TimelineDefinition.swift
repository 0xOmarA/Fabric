package import FabricCore
package import FabricE2EE
package import FabricStore
package import FabricSync

/// The live query of one room's (or thread's) timeline window (ES 1.8.5; DC 7.8): one snapshot reads the window and
/// everything its rows show, the builder makes the rows.
///
/// It listens to what a row is made of: the timeline, relations, redactions, decryption results, own receipts (the
/// read marker), membership (sender names) and summaries, inside its room only, so another room's traffic never
/// costs it a read (`touches`); and to account data marked at its room, which is how a change of the ignored users
/// reaches the timelines of the rooms shared with them (DC 9.9), without every account-wide document re-reading
/// every open timeline.
nonisolated package struct TimelineDefinition: LiveQueryDefinition {
    /// This device of the account: its user decides authorship, mentions and the push rules, the device the
    /// authenticity of decrypted rows.
    package let own: OwnDevice
    private let documents: TimelineDocuments?
    private let createdRoom: RoomId?

    /// A definition for the timelines of `own`'s account.
    package init(own: OwnDevice) {
        self.init(own: own, documents: nil)
    }

    init(own: OwnDevice, documents: TimelineDocuments?, createdRoom: RoomId? = nil) {
        self.own = own
        self.documents = documents
        self.createdRoom = createdRoom
    }

    /// The account's own user.
    package var account: UserId {
        own.user
    }

    /// The inputs a timeline row is made of, at its room or account-wide (the push rules decide each row's highlight, the
    /// unread counts a thread root's unread mark).
    private static let rowInputs: Set<InputKind> = [
        .timeline, .relations, .redactions, .decryption, .receipts, .membership, .summary, .health, .pushRules, .unreadCounts,
    ]

    /// The inputs a timeline row is made of, account data, which concerns it only when marked at its room, outgoing
    /// items, which concern it only when they relate to one of its room's events, and trust, which concerns it wherever
    /// it is marked: authenticity is computed at read time and never stored (EI 1.23), so a verification, an identity
    /// change or a deleted device anywhere re-reads the window, and only the rows whose authenticity changed differ
    /// (PERF-15).
    package var interest: Set<InputKind> {
        Self.rowInputs.union([.accountData, .outgoing, .trust])
    }

    /// Changes of a row input inside the window's room (or account-wide), account data marked at the window's room (an
    /// ignored-user change, DC 9.9), outgoing items marked at one of the room's events (a redaction queued, sending,
    /// cancelled, refused or placed: the row's pending redaction, CR-W14-20), and any trust change concern it. An
    /// outgoing change marked only at the room (a message's own phase) does not: the echoes are read apart from the
    /// window.
    package func touches(_ changes: DirtySet, parameters: TimelineParameters) -> Bool {
        ChangeMatch.touches(changes, kinds: Self.rowInputs, room: parameters.room)
            || changes.touches([.accountData], in: parameters.room)
            || ChangeMatch.touches(changes, kinds: [.trust])
            || changes.scopes(of: .outgoing).contains { scope in
                guard case .event(let room, _) = scope else {
                    return false
                }
                return room == parameters.room
            }
    }

    /// The window and its rows' relations, decryptions, authenticity, highlights and sender names, in one snapshot.
    package func read(_ parameters: TimelineParameters, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> TimelinePage {
        try TimelineSnapshot(own: own, documents: documents, createdRoom: createdRoom).read(parameters, in: snapshot)
    }

    /// Files and links walk the same windows, with full disclosure and relation checks on each candidate.
    package func readForGallery(
        _ parameters: TimelineParameters, includingLinks: Bool, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> TimelinePage {
        try TimelineSnapshot(own: own, purpose: .gallery(includingLinks: includingLinks)).read(parameters, in: snapshot)
    }

    /// Build the rows before the view applies visibility and local echoes.
    package func build(_ page: TimelinePage, parameters: TimelineParameters, prior: TimelineOutput?) -> TimelineOutput {
        let builder = TimelineBuilder(
            classifier: EventClassifier(account: account, thread: parameters.thread, serverNotices: page.serverNotices, formatter: parameters.formatter, documents: documents),
            formatter: parameters.formatter, visibility: parameters.visibility)
        let built = builder.rows(of: page)
        let items = built.items
        let ownLabel: SenderLabel =
            switch page.ownName {
            case .named(let name): .named(name)
            case .notNamed: .userId(account)
            }
        var output = TimelineOutput(
            items: items, liveEdge: page.liveEdge, older: Self.older(of: page, rows: parameters.rows, thread: parameters.thread),
            cursors: page.rows.map(\.cursor), focused: page.focused, own: OwnSender(user: account, label: ownLabel, avatar: page.ownAvatar),
            threadRoot: page.threadRoot.flatMap(builder.item(of:)))
        output.prewarm = Self.rowsToPrepare(items, after: prior)
        output.hiddenRemovals = built.hiddenRemovals
        output.storedThreadReplies = page.storedThreadReplies.compactMap(builder.item(of:))
        output.countedSend = page.countedSend.flatMap(builder.item(of:))
        output.holdsThreadNewest = page.holdsThreadNewest
        output.drawnRowStarts = Self.drawnRowStarts(of: items, in: page.rows)
        output.unreadStart = page.unreadStart
        output.anythingUnread = page.anythingUnread
        output.openingPlacement = page.openingPlacement
        output.mentionedNames = page.mentionedNames
        output.mentionedRooms = page.mentionedRooms
        output.unknownMentioned = page.unknownMentioned
        output.storedAfter = page.storedAfter
        output.newestLeftOutEvent =
            switch page.liveEdge {
            case .continuous, .gapAtEnd, .sealed: built.newestLeftOut
            case .notAtLiveEnd: nil
            }
        output.newestBeyond = page.newestBeyond.compactMap { row in
            if case .event(let event) = row.content { builder.item(of: event) } else { nil }
        }
        return output
    }

    /// Typeset small arrivals and edits before the first display frame. A large catch-up
    /// uses viewport layout, so stop as soon as a ninth row needs work.
    private static func rowsToPrepare(_ items: [TimelineItem], after prior: TimelineOutput?) -> [Int] {
        guard let last = prior else {
            return items.count <= 8 ? Array(items.indices) : []
        }
        guard items.count <= last.items.count + 8 else { return [] }
        var positions: [TimelineRowID: Int] = [:]
        positions.reserveCapacity(last.items.count)
        for i in last.items.indices.reversed() { positions[last.items[i].id] = i }
        var changed: [Int] = []
        for (index, item) in items.enumerated() {
            if let old = positions.removeValue(forKey: item.id), last.items[old] == item { continue }
            guard changed.count < 8 else { return [] }
            changed.append(index)
        }
        return changed
    }

    /// The position among `rows` of the first stored row of each row of `items` that shows stored rows (an event, a
    /// collapsed run, a gap, a boundary), oldest first; day separators and the read marker show none.
    static func drawnRowStarts(of items: [TimelineItem], in rows: [SourceRow]) -> [Int] {
        let positions = Dictionary(rows.enumerated().map { ($0.element.id, $0.offset) }) { first, _ in first }
        return items.compactMap { item in
            switch item.id {
            case .item(let id), .collapsed(first: let id): positions[id]
            case .daySeparator, .readMarker, .windowEdge, .invitationStart: nil
            }
        }
    }

    /// What lies before the window's first row. A main window holds more stored rows before it exactly when the store
    /// does (`TimelinePage.storedBefore`), however many rows it read: one cut short by the live end (Show Newer Messages
    /// reading the newest rows, fewer than it may hold) still has history above it, which it once denied, so the list
    /// neither grew nor showed "Older messages" (B29, 2026-11-18). A thread page counts by its rows: fewer than it asked
    /// for is the thread's start.
    private static func older(of page: TimelinePage, rows: TimelineRows, thread: ThreadSelection) -> OlderHistory {
        guard let first = page.rows.first else {
            return .nothingStored
        }
        switch first.content {
        case .gap(let gap, _): return .gap(gap)
        case .boundary(let boundary): return .boundary(boundary)
        case .event:
            if case .main = thread {
                return page.storedBefore ? .stored : .nothingStored
            }
            return page.rows.count >= rows.value && page.storedBefore ? .stored : .nothingStored
        }
    }
}

/// What a timeline view asks for.
nonisolated package struct TimelineParameters: Sendable, Equatable {
    package let room: RoomId
    /// The main timeline or a thread.
    package let thread: ThreadSelection
    /// Where the window sits.
    package let anchor: TimelineAnchor
    /// How many rows the window holds.
    package let rows: TimelineRows
    /// The formatter of times and days.
    package let formatter: TimeFormatter
    /// The kinds of activity lines the conversation leaves out (DESIGN 3.8.8).
    package let visibility: ActivityLineVisibility
    /// Whether a main-timeline window `before` or `after` a cursor holds the cursor's own row too, as a window grown
    /// from its own first or last row does (`TimelineModel.loadOlder()`, `loadNewer()`).
    package let anchorRow: AnchorRow
    /// A capped main window's explicit continuation. Keep this many stored rows on the other side of the anchor
    /// so the newly read history and the rows already on screen can be built together.
    var continuationOverlap: Int? = nil
    /// What the window holds of where the unread messages start and where it landed, across its reads (R10); nil for
    /// a thread, whose window shows no New line.
    package var unread: UnreadHoldBox? = nil
    /// A cold opening resolves its first anchor in the same snapshot that supplies the rows.
    var opening: TimelineOpening? = nil
    /// How many times Mark as Read was pressed in this window: each press reads the window again, without its line.
    package var dismissals = 0

    /// Parameters from their parts.
    package init(
        room: RoomId, thread: ThreadSelection, anchor: TimelineAnchor, rows: TimelineRows, formatter: TimeFormatter, visibility: ActivityLineVisibility = .everything,
        anchorRow: AnchorRow = .excluded
    ) {
        self.room = room
        self.thread = thread
        self.anchor = anchor
        self.rows = rows
        self.formatter = formatter
        self.visibility = visibility
        self.anchorRow = anchorRow
    }

    /// These parameters with another anchor and row count, the anchor's own row held when `anchorRow` says so.
    func moved(to anchor: TimelineAnchor, rows: TimelineRows, anchorRow: AnchorRow = .excluded, continuationOverlap: Int? = nil) -> TimelineParameters {
        var moved = TimelineParameters(room: room, thread: thread, anchor: anchor, rows: rows, formatter: formatter, visibility: visibility, anchorRow: anchorRow)
        moved.continuationOverlap = continuationOverlap
        moved.unread = unread
        moved.dismissals = dismissals
        return moved
    }

    /// These parameters leaving out the activity lines `visibility` hides.
    func showing(_ visibility: ActivityLineVisibility) -> TimelineParameters {
        var shown = TimelineParameters(room: room, thread: thread, anchor: anchor, rows: rows, formatter: formatter, visibility: visibility, anchorRow: anchorRow)
        shown.continuationOverlap = continuationOverlap
        shown.unread = unread
        shown.opening = opening
        shown.dismissals = dismissals
        return shown
    }

    /// These parameters after one more Mark as Read.
    func dismissing() -> TimelineParameters {
        var dismissed = self
        dismissed.dismissals += 1
        return dismissed
    }
}

/// Whether a window `before` or `after` a cursor holds the cursor's own row.
nonisolated package enum AnchorRow: Sendable, Equatable {
    /// Only the rows strictly before or after it.
    case excluded
    /// The cursor's row too, as the window's newest (`before`) or oldest (`after`) row.
    case included
}

/// Where a window sits (DC `WindowRequest`).
nonisolated package enum TimelineAnchor: Sendable, Hashable {
    /// The newest rows, ending at the live end.
    case liveEnd
    /// The rows just before a cursor.
    case before(WindowCursor)
    /// The rows just after a cursor.
    case after(WindowCursor)
    /// The rows around an event (a permalink, a search result, a notification).
    case around(EventId)
    /// The rows from the account's read position on, a few read ones above it, when messages follow it: a conversation
    /// opened with unread messages lands on the first of them, under the New line (R10, Slack's landing); the newest rows
    /// when nothing follows the position, or the conversation has none.
    case readPosition
    /// A thread's rows just before a key of its order: the thread card moved back from its newest replies.
    case threadBefore(OrderKey)
    /// A thread's rows just after a key of its order, or its newest rows once fewer than a window follow the key.
    case threadAfter(OrderKey)
}

/// How many stored rows a window reads. The bound of DC's 400 (backbone 9.1) is on the rows the list draws: a window
/// grows and moves in pages of 100 and keeps at most `kept` drawn rows when it moves, so it holds at most 400 drawn rows;
/// it reads more stored rows than that only when some of them draw nothing or fold into one line (joins and leaves,
/// hidden events), and then only as many as it takes to reach those drawn rows or the end of what is stored.
nonisolated package struct TimelineRows: Sendable, Hashable {
    /// The small initial read used for interactive openings.
    static let opening = TimelineRows(reading: 28)
    /// The rows of one page.
    package static let page = TimelineRows(clamping: TimelineWindow.pageRows)
    /// The largest window of rows that each draw one row.
    package static let maximum = TimelineRows(clamping: TimelineWindow.maximumRows)
    /// The drawn rows a moved window keeps of the window it moved from: a window holding more drawn rows than this
    /// moves (drops its far end and reads a page past its near end); one holding fewer grows, dropping nothing.
    package static let kept = TimelineWindow.maximumRows - TimelineWindow.pageRows
    /// The most stored rows an ordinary window reads (25 windows of 400). At the cap, the list offers an explicit
    /// continuation, which reads adjacent history in bounded batches while keeping context from the current window.
    package static let storedCap = 25 * TimelineWindow.maximumRows

    /// The count, at least 1.
    package let value: Int

    /// `rows` clamped into 1 to 400.
    package init(clamping rows: Int) {
        value = min(max(rows, 1), TimelineWindow.maximumRows)
    }

    /// `rows` stored rows, at least 1: a window whose stored rows draw fewer rows than they number.
    package init(reading rows: Int) {
        value = max(rows, 1)
    }

    /// The window grown by one page, still within the bounds.
    package var grown: TimelineRows {
        TimelineRows(clamping: value + TimelineWindow.pageRows)
    }
}

/// What a timeline's builder produces.
nonisolated package struct TimelineOutput: Sendable {
    /// Removed messages whose tombstones the activity settings hide in this window.
    var hiddenRemovals: Set<EventId> = []
    /// The rows, oldest first.
    package let items: [TimelineItem]
    /// Positions to typeset ahead of display for a small live update.
    package internal(set) var prewarm: [Int] = []
    /// Whether the newest row is the live end.
    package let liveEdge: LiveEdgeState
    /// What lies before the first row.
    package let older: OlderHistory
    /// The cursors of the window's stored rows, oldest first, for moving the window.
    package let cursors: [RowCursorPosition]
    /// The placed event a window around an event centres: the anchor's event, or the original when the anchor is an
    /// edit (DC 7.5); `nil` for other anchors and for an event the store has not placed.
    package let focused: EventId?
    /// The account as its echoes name it: its user and its label in the room now.
    package var own: OwnSender? = nil
    /// A thread window's root as a row shows it, read in the window's snapshot (DESIGN.md C54); nil in the main timeline
    /// and while the store does not hold the root.
    package let threadRoot: TimelineItem?
    /// Cached replies to draw while fetching the thread's history. They have no thread cursors of their own.
    package var storedThreadReplies: [TimelineItem] = []
    /// The summary counts this reply before it joins the ordered rows.
    var countedSend: TimelineItem?
    /// Whether a thread window holds the thread's newest rows, where its echoes follow; a main window says so by its
    /// live edge instead.
    package var holdsThreadNewest = true
    /// The position among `cursors` of the first stored row of each row the list draws from them (an event, a collapsed
    /// run, a gap, a boundary), oldest first, which is how many rows the window draws and where each begins; `nil` for an
    /// output not built from a page, which counts every stored row as a drawn row.
    package var drawnRowStarts: [Int]? = nil
    /// The unread batch offered by the bar. The divider may outlive it.
    package var unreadStart: UnreadStartPosition = .nothingUnread
    /// Whether the store counts anything of the main timeline unread now.
    package var anythingUnread = false
    /// The opening decision the store used for these rows.
    var openingPlacement: TimelineOpeningPlacement?
    /// The names of the people the window's messages mention, as the store holds them (`TimelinePage.mentionedNames`),
    /// which the list teaches its pills before it lays the rows out.
    package var mentionedNames: [UserId: UserText] = [:]
    /// The rooms behind the aliases the window's messages link to (`TimelinePage.mentionedRooms`).
    package var mentionedRooms: [RoomAlias: RoomId] = [:]
    /// The people the window's messages mention of whom the store holds nothing (`TimelinePage.unknownMentioned`).
    package var unknownMentioned: [UserId] = []
    /// Whether the store holds rows after the window's last row (a main window; true for any other output).
    package var storedAfter = true
    /// The rows the newest stored events beyond a window that does not reach them show, newest last (a main window;
    /// empty otherwise): what the list counts for its new-messages pill while the reader reads older history.
    package var newestBeyond: [TimelineItem] = []
    /// The newest event from someone else that the window leaves out after its last row (an activity line the
    /// conversation hides, a line folded into a new room's setup, a reaction or an edit), when the window reaches the live
    /// end; nil when a row shows after every such event, and in a window short of the live end. A read up to the last
    /// row reads it too, so the conversation is not left unread by lines nobody can see (DESIGN 3.8.8.7).
    package var newestLeftOutEvent: EventId? = nil
}

/// What lies before a window's first row.
nonisolated package enum OlderHistory: Sendable, Equatable {
    /// A gap: scrolling up asks DC to fill it.
    case gap(HistoryGap)
    /// The start of reachable history.
    case boundary(TimelineBoundary)
    /// More stored rows: scrolling up moves the window.
    case stored
    /// Nothing more is stored and no gap is known.
    case nothingStored
}

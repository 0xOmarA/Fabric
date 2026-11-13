package import FabricCore
package import FabricE2EE
package import FabricStore
package import FabricSync

/// The live query of one room's (or thread's) timeline window (ES 1.8.5; DC 7.8): one snapshot reads the window and
/// everything its rows show, the builder makes the rows and the diff by identity.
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

    /// A definition for the timelines of `own`'s account.
    package init(own: OwnDevice) {
        self.own = own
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
            || !changes.restricted(to: [.accountData], .room(parameters.room)).isEmpty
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
        try TimelineSnapshot(own: own).read(parameters, in: snapshot)
    }

    /// The rows of `page` and the diff from what the table shows.
    package func build(_ page: TimelinePage, parameters: TimelineParameters, prior: Prior<TimelineOutput>) -> TimelineOutput {
        let builder = TimelineBuilder(
            classifier: EventClassifier(account: account, thread: parameters.thread, serverNotices: page.serverNotices, formatter: parameters.formatter),
            formatter: parameters.formatter, churn: parameters.churn)
        let items = builder.items(of: page)
        let diff: ListDiff =
            switch prior {
            case .nothingShown: .inserting(count: items.count)
            case .shown(let shown): ListDiffer.diff(from: shown.items, to: items)
            }
        let ownLabel: SenderLabel =
            switch page.ownName {
            case .named(let name): .named(name)
            case .notNamed: .userId(account)
            }
        var output = TimelineOutput(
            items: items, diff: diff, liveEdge: page.liveEdge, older: Self.older(of: page, rows: parameters.rows),
            cursors: page.rows.map(\.cursor), focused: page.focused, own: OwnSender(user: account, label: ownLabel, avatar: page.ownAvatar),
            threadRoot: page.threadRoot.flatMap(builder.item(of:)))
        output.holdsThreadNewest = page.holdsThreadNewest
        return output
    }

    /// What lies before the window's first row.
    private static func older(of page: TimelinePage, rows: TimelineRows) -> OlderHistory {
        guard let first = page.rows.first else {
            return .nothingStored
        }
        switch first.content {
        case .gap(let gap, _): return .gap(gap)
        case .boundary(let boundary): return .boundary(boundary)
        case .event: return page.rows.count >= rows.value ? .stored : .nothingStored
        }
    }
}

/// What a timeline view asks for.
nonisolated package struct TimelineParameters: Sendable, Equatable {
    /// The room.
    package let room: RoomId
    /// The main timeline or a thread.
    package let thread: ThreadSelection
    /// Where the window sits.
    package let anchor: TimelineAnchor
    /// How many rows the window holds.
    package let rows: TimelineRows
    /// The formatter of times and days.
    package let formatter: TimeFormatter
    /// How the joins, leaves and profile changes that fold into runs show.
    package let churn: TimelineChurn

    /// Parameters from their parts.
    package init(
        room: RoomId, thread: ThreadSelection, anchor: TimelineAnchor, rows: TimelineRows, formatter: TimeFormatter, churn: TimelineChurn = .folded
    ) {
        self.room = room
        self.thread = thread
        self.anchor = anchor
        self.rows = rows
        self.formatter = formatter
        self.churn = churn
    }

    /// These parameters with another anchor and row count.
    func moved(to anchor: TimelineAnchor, rows: TimelineRows) -> TimelineParameters {
        TimelineParameters(room: room, thread: thread, anchor: anchor, rows: rows, formatter: formatter, churn: churn)
    }

    /// These parameters showing churn as `churn`.
    func showing(_ churn: TimelineChurn) -> TimelineParameters {
        TimelineParameters(room: room, thread: thread, anchor: anchor, rows: rows, formatter: formatter, churn: churn)
    }
}

/// How a timeline shows the membership changes that fold into runs: joins, a member's own leaves, declined and
/// cancelled invitations, invites and profile changes (DESIGN.md 3.8.2, [C46]). Removals, bans, unbans, knocks and any
/// change with a reason are never folded or hidden: they stand as rows of their own either way.
nonisolated package enum TimelineChurn: Sendable, Equatable {
    /// One change as itself, two or more in a row as one collapsed run.
    case folded
    /// Not shown: the conversation's Show Joins and Leaves is off.
    case hidden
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
    /// A thread's rows just before a key of its order: the thread card moved back from its newest replies.
    case threadBefore(OrderKey)
    /// A thread's rows just after a key of its order, or its newest rows once fewer than a window follow the key.
    case threadAfter(OrderKey)
}

/// How many rows a window holds: clamped into 1 to DC's 400 (backbone 9.1), grown in pages of 100.
nonisolated package struct TimelineRows: Sendable, Hashable {
    /// The rows of one page.
    package static let page = TimelineRows(clamping: TimelineWindow.pageRows)
    /// The largest window.
    package static let maximum = TimelineRows(clamping: TimelineWindow.maximumRows)

    /// The count, 1 to 400.
    package let value: Int

    /// `rows` clamped into the window bounds.
    package init(clamping rows: Int) {
        value = min(max(rows, 1), TimelineWindow.maximumRows)
    }

    /// The window grown by one page, still within the bounds.
    package var grown: TimelineRows {
        TimelineRows(clamping: value + TimelineWindow.pageRows)
    }
}

/// What a timeline's builder produces.
nonisolated package struct TimelineOutput: Sendable {
    /// The rows, oldest first.
    package let items: [TimelineItem]
    /// The change from the rows shown before.
    package let diff: ListDiff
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
    /// Whether a thread window holds the thread's newest rows, where its echoes follow; a main window says so by its
    /// live edge instead.
    package var holdsThreadNewest = true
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

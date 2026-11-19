package import FabricStore

/// A count with its certainty (DC 11.3, backbone 5.5 "Unread count"; refines backbone 5.5 by DC 22, row 22.1).
///
/// `exact` is reported only when every event after the scope's effective read position is stored, placed and
/// classified with the current push rules. Anything less is a lower bound that says why, so the room list can
/// show "3+" and never a confident wrong number (C42).
///
/// ```swift
/// switch counts.notify {
/// case .exact(let n): badge(n)
/// case .atLeast(let n, let uncertainty): badge(n, plus: uncertainty.causes)
/// }
/// ```
package enum UnreadCount: Sendable, Equatable {
    /// Every event after the effective receipt is stored and classified.
    case exact(Int)
    /// A lower bound; the causes say why. The cause set is empty only for a scope over the 1,000-event cap
    /// (DC 11.4: "reports `atLeast(1000, ...)` with the same cause set").
    case atLeast(Int, UnreadUncertainty)

    /// The number, exact or a lower bound.
    package var value: Int {
        switch self {
        case .exact(let value), .atLeast(let value, _): value
        }
    }
}

/// Why a count is a lower bound; several causes may hold at once (DC 11.3).
package struct UnreadUncertainty: Sendable, Equatable {
    /// The causes.
    package let causes: Set<UnreadUncertaintyCause>

    /// An uncertainty of the given causes.
    package init(causes: Set<UnreadUncertaintyCause>) {
        self.causes = causes
    }
}

/// One cause of uncertainty (DC 11.3).
package enum UnreadUncertaintyCause: Sendable, Hashable {
    /// A gap lies between the effective receipt and the live end.
    case gap(GapID)
    /// The user's own receipt for this scope is not loaded yet (bootstrap).
    case ownReceiptUnknown
    /// Some counted events are undecryptable, so notify and highlight may be higher.
    case undecryptable(count: Int)
    /// Push rules changed and this room is queued for recount (DC 4.2).
    case rulesChanged
}

/// The three counts of one scope, which always share one certainty (DC 11.3): unread events, those whose push
/// decision notifies, and those that highlight.
package struct ScopeCounts: Sendable, Equatable {
    /// Events that count as unread (`UnreadRules`).
    package let unread: UnreadCount
    /// Counted events whose push decision notifies (the envelope decision for undecryptable ones).
    package let notify: UnreadCount
    /// Counted events whose push decision highlights.
    package let highlight: UnreadCount

    /// Counts from their parts.
    package init(unread: UnreadCount, notify: UnreadCount, highlight: UnreadCount) {
        self.unread = unread
        self.notify = notify
        self.highlight = highlight
    }
}

/// Which count a `room_unread` row covers (`room_unread.thread`, DC 3.5, 11.3).
package enum UnreadScope: Sendable, Hashable {
    /// The room total: the main timeline plus the replies that mention the user in any thread (U3, the owner's report
    /// R18, `RoomTotal`): a plain reply in a thread counts nowhere in it, so reading the main timeline to its end clears
    /// the conversation.
    case roomTotal
    /// The threads the user follows, summed: what a Threads place outside the conversation reads; stored only while it
    /// counts something, as a thread's row.
    case followedThreads
    /// One timeline of the room.
    case timeline(TimelineScope)
}

/// One timeline of a room as counts and read positions see it: the main timeline or one thread (spec threaded
/// receipts; thread roots belong to main).
package enum TimelineScope: Sendable, Hashable, Comparable {
    /// The main timeline, including events whose thread is not resolved yet.
    case main
    /// The thread with this root.
    case thread(root: EventNid)

    /// Main first, then threads by root.
    package static func < (lhs: TimelineScope, rhs: TimelineScope) -> Bool {
        switch (lhs, rhs) {
        case (.main, .main): false
        case (.main, .thread): true
        case (.thread, .main): false
        case (.thread(let left), .thread(let right)): left < right
        }
    }
}

/// The counts of one room as presentation and PN read them.
package struct RoomUnreadCounts: Sendable, Equatable {
    /// The room total.
    package let total: ScopeCounts
    /// The main timeline.
    package let main: ScopeCounts
    /// Threads with unread activity, by root; a thread without unread events has no entry.
    package let threads: [EventNid: ScopeCounts]
    /// The room's `m.marked_unread` flag (U13), shown separately from the counts.
    package let markedUnread: MarkedUnread

    /// Counts from their parts.
    package init(total: ScopeCounts, main: ScopeCounts, threads: [EventNid: ScopeCounts], markedUnread: MarkedUnread) {
        self.total = total
        self.main = main
        self.threads = threads
        self.markedUnread = markedUnread
    }
}

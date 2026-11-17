package import FabricCore
package import FabricStore

/// A bounded, immutable window over one sequence of a room's order, built by one reader query (DC 7.8).
///
/// Gaps and boundaries are rows like events, so no window ever presents the events on both sides of a gap as
/// contiguous (C44). Rows are identified by `TimelineItemID`, which survives every later insertion, so
/// presentation diffs windows by identity and keeps its scroll anchor as (identity, offset).
///
/// The design's `freshness: StreamFreshness` is not carried here: `StreamFreshness` belongs to the sync
/// engine (DC 6.3), and the repository that hands windows to presentation attaches it.
package struct TimelineWindow: Sendable, Equatable {
    /// The most rows a window holds (backbone 9.1: 400, read in pages of 100).
    package static let maximumRows = 400
    /// The rows of one page when a window grows toward an edge.
    package static let pageRows = 100

    /// Items in order, oldest first, at most `maximumRows`.
    package let items: [TimelineRow]
    /// Whether the newest item is the live end, and of what kind.
    package let liveEdge: LiveEdgeState
    /// The store version the window reflects.
    package let version: StoreVersion
}

/// One row of a window.
package struct TimelineRow: Sendable, Equatable {
    /// The row's stable identity.
    package let id: TimelineItemID
    /// Its position: the cursor of the next window toward either side.
    package let cursor: WindowCursor
    /// What the row shows.
    package let content: TimelineRowContent
}

/// What a row shows.
package enum TimelineRowContent: Sendable, Equatable {
    /// A stored event.
    case event(TimelineEventRow)
    /// Unknown events, rendered as "load more" or "history unavailable here".
    case gap(TimelineGapRow)
    /// The start of reachable history.
    case boundary(TimelineBoundary)
}

/// The stored columns of an event row; `DisplayRules` and the effective-content join of later packages
/// decide how it renders (DC 7.8, 8.3).
package struct TimelineEventRow: Sendable, Equatable {
    /// The event ID.
    package let id: EventId
    /// Its interned integer.
    package let nid: EventNid
    /// The sender.
    package let sender: UserId
    /// The outer type.
    package let type: EventType
    /// `origin_server_ts`, display only.
    package let originTimestamp: ServerInstant
    /// How far the envelope decoded.
    package let decode: DecodeOutcome
    /// Whether `raw` holds the redacted form.
    package let redaction: RedactionState
    /// The stored bytes.
    package let raw: [UInt8]
}

/// The columns of a gap row that presentation needs.
package struct TimelineGapRow: Sendable, Equatable {
    /// The gap.
    package let id: GapID
    /// Why it exists.
    package let cause: GapCause
    /// Whether a fill is retrying or the server cannot fill it.
    package let fill: GapFill
}

/// One item of a timeline window as presentation sees it; identities are stable across every update (DC 7.2).
package enum TimelineItemID: Sendable, Hashable {
    /// A remote event.
    case event(EventId)
    /// A local echo; keeps this identity after the server assigns an event ID (DC 12.6).
    case outgoing(TransactionId)
    /// A gap.
    case gap(GapID)
    /// A gap of a thread's order (DC 8.5): its own rowid space, so never a `gap`.
    case threadGap(ThreadGapID)
    /// A boundary of a sequence, at its place: a sequence may hold more than one of a kind (DC 7.3 places a
    /// `visibilityLimit` wherever the server said no earlier events are available, at the live end or when paging back),
    /// so the order key keeps two of them two rows.
    case boundary(SequenceID, TimelineBoundary, OrderKey)
    /// A synthetic separator, derived deterministically from its neighbours by presentation.
    case dateSeparator(DayStamp, after: AnchorID)
}

/// A calendar day in the user's time zone, as presentation computes it for a date separator: its Gregorian year, month
/// and day, whatever calendar the user reads dates in.
package struct DayStamp: Sendable, Hashable {
    /// The year.
    package let year: Int
    /// The month, 1 to 12.
    package let month: Int
    /// The day, 1 to 31.
    package let day: Int

    /// Validates the month and the day.
    package init(year: Int, month: Int, day: Int) throws(DayStampError) {
        guard (1...12).contains(month), (1...31).contains(day) else {
            throw .outOfRange
        }
        self.year = year
        self.month = month
        self.day = day
    }
}

/// The displayable item a date separator follows.
package enum AnchorID: Sendable, Hashable {
    /// A remote event.
    case event(EventId)
    /// A local echo.
    case outgoing(TransactionId)
}

/// The live end as the window sees it.
package enum LiveEdgeState: Sendable, Equatable {
    /// The window ends at the continuous live end.
    case continuous
    /// The window ends at the live end but a gap at the live end is unfilled.
    case gapAtEnd(GapID)
    /// The window ends at the live end, which follows no stream and has no gap row: own membership left, or a
    /// continuity loss awaiting its skeleton (DC 6.8).
    case sealed
    /// The window does not reach the live end (older history, or an island).
    case notAtLiveEnd
}

/// A position in a sequence; windows extend before or after it.
package struct WindowCursor: Sendable, Hashable {
    /// The sequence.
    package let sequence: SequenceID
    /// The key.
    package let order: OrderKey

    /// The position `order` in `sequence` (a cursor a caller kept, such as agent access's sealed message cursor).
    package init(sequence: SequenceID, order: OrderKey) {
        self.sequence = sequence
        self.order = order
    }
}

/// Which rows a window holds.
package enum WindowRequest: Sendable, Equatable {
    /// The newest rows of main, ending at the live end.
    case latest(WindowRows)
    /// The rows just before a cursor.
    case before(WindowCursor, WindowRows)
    /// The rows just after a cursor.
    case after(WindowCursor, WindowRows)
    /// The rows around a placed event, half before it and the rest from it on (a permalink or a search hit).
    case around(EventId, WindowRows)
}

/// The number of rows of a window: 1 to `TimelineWindow.maximumRows`.
package struct WindowRows: Sendable, Hashable {
    /// The count.
    package let count: Int

    /// Validates a count.
    package init(_ count: Int) throws(WindowRowsError) {
        guard (1...TimelineWindow.maximumRows).contains(count) else {
            throw .outOfRange(count)
        }
        self.count = count
    }
}

/// The result of a window read.
package enum TimelineWindowRead: Sendable, Equatable {
    /// The window.
    case window(TimelineWindow)
    /// The focus event of `around` is not placed in any sequence: the caller fetches `/context` (DC 7.5).
    case focusNotPlaced
}

/// Why a day stamp was refused.
package enum DayStampError: Error, Sendable, Equatable {
    /// The month is not 1 to 12 or the day not 1 to 31.
    case outOfRange
}

/// Why a window size was refused.
package enum WindowRowsError: Error, Sendable, Equatable {
    /// A window holds 1 to `TimelineWindow.maximumRows` rows.
    case outOfRange(Int)
}

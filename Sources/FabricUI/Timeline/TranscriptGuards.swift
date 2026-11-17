package import FabricPresentation

/// A guard of the transcript that fired: each repairs or stops a fault the app should never have, and each is recorded
/// on the transcript (`TimelineViewController.alarms`), so a test in which one fires fails unless it says it expects it
/// (a guard must never hide a fault from the tests).
nonisolated package enum TranscriptAlarm: Sendable, Hashable, CaseIterable {
    /// The list swapped between two sets of rows on its own and was held (`ListLoopAlarm`).
    case listSwapping
    /// Rows with a repeated identity were left out (`UniqueRows`).
    case repeatedRows
    /// A row's text measurement was not cached where it was needed and was measured again on the main actor.
    case measurementLost
    /// Row views kept leaving their rows on passes with no update before them (`TimelineTableView.rowViewsKeepLeaving`).
    case rowViewsKeepLeaving
}

/// Notices the transcript's list swapping between the same two sets of rows with nothing arriving and nothing done by
/// the person (owner's recording 2026-11-16 21:13: two pictures alternating three times a second, an update every 67 ms,
/// no request to the server): its own history requests feed each other. On the third swap in a row the list is held:
/// it asks for no more history until the person scrolls or acts or something arrives, and the window says so once in
/// the log.
///
/// ```swift
/// if alarm.applied(rows: target.map(\.id), arrived: !arrivals.isEmpty) { holdHistory() }
/// ```
nonisolated package struct ListLoopAlarm: Sendable, Equatable {
    /// The swaps in a row that hold the list.
    package static let swapsBeforeHold = 3

    /// The last two sets of rows shown, oldest first, as their rows' identities.
    private var recent: [[TimelineRowID]] = []
    /// The swaps in a row since the person last acted or something arrived.
    private var swaps = 0
    /// Whether the list is held: it asks for no history until the person acts.
    package private(set) var held = false

    /// An alarm that has seen nothing.
    package init() {}

    /// An update showed `rows`, bringing something new when `arrived` (which lets a held list go); answers true when this
    /// update holds the list.
    package mutating func applied(rows: [TimelineRowID], arrived: Bool) -> Bool {
        defer {
            if recent.last != rows {
                recent.append(rows)
                if recent.count > 2 {
                    recent.removeFirst()
                }
            }
        }
        if arrived {
            swaps = 0
            held = false
            return false
        }
        guard recent.last != rows else {
            return false
        }
        if recent.count == 2, recent[0] == rows {
            swaps += 1
        } else {
            swaps = 0
        }
        guard swaps >= Self.swapsBeforeHold, !held else {
            return false
        }
        held = true
        return true
    }

    /// The person scrolled, typed or chose something: the list may ask for history again.
    package mutating func personActed() {
        swaps = 0
        held = false
        recent = []
    }
}

/// Rows with each identity once: the table's updates, heights and row views are keyed by a row's identity, so a repeated
/// one would take another row's height and leave rows off their places.
nonisolated package enum UniqueRows {
    /// `rows` without any row whose identity an earlier row has, and how many were left out.
    package static func firstOfEach(_ rows: [TimelineItem]) -> (rows: [TimelineItem], dropped: Int) {
        var seen = Set<TimelineRowID>()
        seen.reserveCapacity(rows.count)
        let kept = rows.filter { seen.insert($0.id).inserted }
        return (kept, rows.count - kept.count)
    }
}

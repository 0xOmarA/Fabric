package import FabricCore
package import FabricSync

/// The continuation rule of a notification gap fill (PN 1.7.7 rule 4), applied by the ledger in each page's
/// transaction: the fill is bounded by what can still notify, never by an event count a busy night exceeds.
///
/// The work ends when DC reports the gap closed or `unavailable`, when the page placed the room's own join
/// transition (everything older is pre-join history), when the page's oldest placed event is known to be older
/// than `notifyMaxAge`, or when the safety cap of 50 pages is reached. Otherwise it continues, at `deep`
/// priority once two pages are done, so every other gap's first pages run before a deep walk goes on.
///
/// ```swift
/// switch GapContinuation.decide(GapPageFacts(gap: .open, ownJoin: .notPlaced, oldestAge: age, pagesDone: 3), priority: .other) {
/// case .continues(let priority): update(priority)
/// case .ends(let reason): delete(reason)
/// }
/// ```
package enum GapContinuation {
    /// The safety cap of PN 1.7.7: 50 pages of 100 events.
    package static let pageCap = 50
    /// Pages after which the work runs at `deep` priority.
    package static let deepAfter = 2

    /// Keep the urgent pages small and stay inside the remaining budget near its end.
    static func batch(priority: GapPriority, pagesDone: Int64) -> GapFillBatch {
        let units = GapFillBatch.units(placing: Int(GapFillBatch.deep.rawValue))
        return priority == .deep && pagesDone <= Int64(pageCap) - units ? .deep : .recent
    }

    /// The decision after a page whose facts are `facts`, for work currently at `priority`.
    package static func decide(_ facts: GapPageFacts, priority: GapPriority, policy: CatchUpPolicy = .standard) -> GapContinuationDecision {
        switch facts.gap {
        case .closed: return .ends(.gapClosed)
        case .unavailable: return .ends(.gapUnavailable)
        case .open: break
        }
        if case .placed = facts.ownJoin {
            return .ends(.reachedOwnJoin)
        }
        if policy.isTooOld(facts.oldestAge) {
            return .ends(.olderThanNotifyMaxAge)
        }
        guard facts.pagesDone < pageCap else {
            return .ends(.safetyCap)
        }
        return .continues(facts.pagesDone >= deepAfter ? .deep : priority)
    }
}

/// What one gap-fill page showed about its gap.
package struct GapPageFacts: Sendable, Equatable {
    /// Where the gap stands after the page.
    package let gap: GapStanding
    /// Whether the page placed the room's own join transition event.
    package let ownJoin: OwnJoinPlacement
    /// The clamped age of the page's oldest placed event.
    package let oldestAge: Knowledge<EventAge>
    /// Pages placed so far, this one included.
    package let pagesDone: Int

    /// Facts from their parts.
    package init(gap: GapStanding, ownJoin: OwnJoinPlacement, oldestAge: Knowledge<EventAge>, pagesDone: Int) {
        self.gap = gap
        self.ownJoin = ownJoin
        self.oldestAge = oldestAge
        self.pagesDone = pagesDone
    }
}

/// Where a gap stands after a transaction.
package enum GapStanding: Sendable, Equatable {
    /// Still open and fillable.
    case open
    /// Closed (deleted by the merge, or a boundary reached).
    case closed
    /// DC marked it `unavailable`: no fill can progress.
    case unavailable
}

/// Whether a page placed the own join transition.
package enum OwnJoinPlacement: Sendable, Equatable {
    /// It did.
    case placed
    /// It did not.
    case notPlaced
}

/// What happens to a gap's work after a page.
package enum GapContinuationDecision: Sendable, Equatable {
    /// The fill goes on at this priority.
    case continues(GapPriority)
    /// The work row is deleted and its intent ends.
    case ends(GapWorkEnd)
}

/// Why gap work ended.
package enum GapWorkEnd: Sendable, Equatable {
    /// DC reported the gap closed.
    case gapClosed
    /// DC reported the gap `unavailable`.
    case gapUnavailable
    /// The page placed the own join transition.
    case reachedOwnJoin
    /// The oldest placed event is older than `notifyMaxAge`.
    case olderThanNotifyMaxAge
    /// 50 pages were placed.
    case safetyCap
}

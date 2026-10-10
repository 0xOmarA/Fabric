package import FabricCore
package import FabricStore

/// Why pagination is wanted (DC 7.4); decides the gap, the budget, the request priority and the commit's
/// `PaginationPurpose`.
package enum PaginationDemand: Sendable, Equatable {
    /// A visible gap in an open timeline, until this many rows that render were added or the budget ends.
    case visibleGap(GapID, targetVisibleItems: VisibleItemTarget)
    /// One page into this gap for a `sync.notificationGapFill` intent (PN 1.7.7); the intent itself runs its
    /// pages through the same exchange, and this demand serves a caller that holds the gap's ID.
    case notificationGapFill(GapID)
    /// The newest gap of main, between the read position and the live end, for exact counts (DC 11.3); app
    /// only.
    case unreadGap(RoomId)
    /// The oldest gap of main, toward the room's start, for search coverage (DC 14.7); app only.
    case searchBackfill(RoomId)
    /// A focused view around an event (DC 7.5).
    case focus(RoomId, EventId)
    /// A thread gap at the top of an open thread view (DC 8.5 "Filling"): `/relations` pages into it until this many
    /// replies were placed, the gap closed, or the budget ends.
    case threadGap(ThreadGapID, targetReplies: VisibleItemTarget)
    /// One page of the room's thread list from `/threads` (DC 8.5 "Thread list"), the newest roots when `from` is
    /// absent, else the page after the one whose `next_batch` it is; the roots and their bundled latest replies are
    /// stored, and the list's order comes from the thread summaries they feed.
    case threadList(RoomId, from: PaginationToken?)
}

/// How many rows a `visibleGap` demand wants added: at least one.
package struct VisibleItemTarget: Sendable, Hashable {
    /// The count.
    package let count: Int

    /// Validates a positive count.
    package init(_ count: Int) throws(VisibleItemTargetError) {
        guard count > 0 else {
            throw .notPositive(count)
        }
        self.count = count
    }
}

/// Pagination of one room in one direction (DC 7.4, timeline report mode 6).
package enum PaginationState: Sendable, Equatable {
    /// Nothing in flight.
    case idle
    /// One request in flight for this gap; further demands for it wait for its result.
    case loading(GapID)
    /// A boundary was reached.
    case exhausted(TimelineBoundary)
    /// Failed; retried under the retry policy with the gap's attempt count, never in a tight loop.
    case failing(GapID, FailureClass)
}

/// What a demand did.
package enum PaginationResult: Sendable, Equatable {
    /// Pages were requested; what they placed and why the demand stopped.
    case paged(PaginationReport)
    /// There is nothing to fill: the gap is gone, or the room has no gap of the kind the demand wants.
    case nothingToFill
    /// The gap is `unavailable` ("history unavailable here"); `resetUnavailable` is the user's retry.
    case unavailable(GapID)
    /// The last request failed; the gap waits for its retry instant.
    case failing(GapID, FailureClass)
    /// A focused view.
    case focused(FocusResult)
    /// The store could not be read or written.
    case storeFailed(StoreFailure)
    /// The last `/relations` request into this thread gap failed; the gap waits for its retry instant.
    case threadFailing(ThreadGapID, FailureClass)
    /// A thread list page was stored.
    case threadListed(ThreadListPage)
    /// The thread list request of this room failed; the next request asks again.
    case threadListFailing(RoomId, FailureClass)
}

/// What the pages of one demand did.
package struct PaginationReport: Sendable, Equatable {
    /// Requests sent.
    package let requests: Int
    /// Events newly placed in any sequence.
    package let placed: Int
    /// Of those, rows that render on their own.
    package let visible: Int
    /// Gaps placed and coalesced by the merges, for PN's ledger and views.
    package let reports: [MergeReport]
    /// Why the demand stopped.
    package let stop: PaginationStop
}

/// Why a demand stopped paging.
package enum PaginationStop: Sendable, Equatable {
    /// The gap closed: the events on both sides are contiguous now.
    case gapClosed
    /// A boundary was reached.
    case boundary(TimelineBoundary)
    /// Enough rows were added.
    case targetReached
    /// The demand's budget of requests was spent (empty pages included); the next scroll continues.
    case budgetSpent
    /// The page moved nothing; the gap counts it under the progress rule and is retried later.
    case noProgress
    /// The gap became `unavailable`.
    case unavailable(GapID)
    /// The room's epoch or the gap changed while the request ran; nothing was written.
    case discardedStale
    /// A one-page demand placed its page.
    case pageDone
}

/// Why a visible-item target was refused.
package enum VisibleItemTargetError: Error, Sendable, Equatable {
    /// The count was zero or negative.
    case notPositive(Int)
}

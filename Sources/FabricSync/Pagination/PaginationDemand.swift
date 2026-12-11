package import FabricCore
package import FabricStore

/// Why pagination is wanted (DC 7.4); decides the gap, the budget, the request priority and the commit's
/// `PaginationPurpose`.
package enum PaginationDemand: Sendable, Equatable {
    /// A visible gap in an open timeline, until this many rows that render were added or the budget ends.
    case visibleGap(GapID, targetVisibleItems: VisibleItemTarget)
    /// A visible gap the reader comes to reading down, below the rows they read: paged forward from its older side when
    /// it has a forward token, so the rows arrive right after what they read, otherwise backward as `visibleGap`; until
    /// this many rows that render were added or the budget ends.
    case visibleGapReadingDown(GapID, targetVisibleItems: VisibleItemTarget)
    /// One page into this gap for a `sync.notificationGapFill` intent (PN 1.7.7); the intent itself runs its
    /// pages through the same exchange, and this demand serves a caller that holds the gap's ID.
    case notificationGapFill(GapID)
    /// The newest gap of main, between the read position and the live end, for exact counts (DC 11.3); app
    /// only.
    case unreadGap(RoomId)
    /// The oldest gap of main, toward the room's start, for search coverage (DC 14.7); app only.
    case searchBackfill(RoomId)
    /// One page of 250 events into the newest gap of main, at `maintenance` priority, for the history fetch of search
    /// (`docs/research/search-coverage.md` 2.2): the fetch asks again page by page, so it decides the order between rooms
    /// after every page; app only.
    case historyFetch(RoomId)
    /// A focused view around an event (DC 7.5); a link to an edit focuses its original.
    case focus(RoomId, EventId)
    /// Jump to date (DC 9.9): `/timestamp_to_event` names the event nearest to the instant in the direction, which is
    /// focused like a permalink; the result names the nearest message to centre on, paging that way within the
    /// demand's budget when the placed events hold none.
    case focusDate(RoomId, ServerInstant, PaginationDirection)
    /// A thread gap at the top of an open thread view (DC 8.5 "Filling"): `/relations` pages into it until this many
    /// replies were placed, the gap closed, or the budget ends.
    case threadGap(ThreadGapID, targetReplies: VisibleItemTarget)
    /// The first open of a thread whose order the store does not hold (DC 8.5 "First open"): the order is seeded with
    /// one open thread gap from the room's live sync position, which `/relations` then fills like a `threadGap`.
    case threadStart(RoomId, root: EventId, targetReplies: VisibleItemTarget)
    /// One maintenance page of a stored thread's history, after room history work.
    case threadHistory(ThreadHistoryWork)
    /// Reconcile a batch of thread gaps from the stored main timelines without using the network.
    case localThreadHistory([ThreadHistoryWork])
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
    /// A jump to date.
    case focusedDate(DateFocusResult)
    /// The store could not be read or written.
    case storeFailed(StoreFailure)
    /// The last `/relations` request into this thread gap failed; the gap waits for its retry instant.
    case threadFailing(ThreadGapID, FailureClass)
    /// A thread's first open could not seed its order: this process does not own the account (`ownershipLost`); the
    /// view asks again once it does.
    case threadNotStarted(FailureClass)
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

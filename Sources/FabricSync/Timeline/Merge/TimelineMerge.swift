package import FabricCore
package import FabricStore

/// Places a server-ordered batch into a room's persisted order (DC 7.3): the one timeline write of every
/// source (sync append, pagination page, context island, bootstrap chunk), so a page can never be spliced
/// differently from a sync batch (C45).
///
/// The steps, for batch B (oldest first) at a site:
/// 1. Split B into events already placed in the room (any sequence) and unknown events; a placed event never
///    moves, so scroll anchors and receipt positions stay stable.
/// 2. Fold every sequence holding a known event of B into one target (main whenever main is involved): at the
///    live end each such island is spliced after main's last item (attack R2-INTEGRITY-01); elsewhere it is
///    re-keyed next to the target's known event that B puts beside it.
/// 3. Place each maximal run of unknown events immediately before its newer known neighbour in B, else
///    immediately after its older one, else at the site, in server order.
/// 4. Delete the gaps that B proves empty (between consecutive events of B, and between B and the site's
///    neighbour), then close or keep the site's gap by the table of DC 7.3 step 4, and coalesce gaps that
///    became adjacent (the older row survives under its ID).
/// 5. Record the page boundary eviction needs (DC 16): a backward page's `end`, or a sync timeline's `prev_batch`
///    (spaced, `PageBoundaries`), on B's oldest event in the main sequence.
///
/// ```swift
/// let evidence = ContinuityEvidence.ofSync(edges, eventCount: batch.events.count,
///                                          liveEnd: try TimelineMerge.liveEnd(of: room, in: txn))
/// let outcome = try TimelineMerge.apply(batch, at: .liveEnd, evidence: evidence, in: &txn)
/// ```
package enum TimelineMerge {
    /// Applies `batch` at `site`, returning what happened, inside the room's transaction (and savepoint).
    ///
    /// The batch's edges must match the site, and the evidence must be one the site can carry: sync edges
    /// with `streamContinuous` or `none` at the live end, a page with `paginationResponse` at a gap, context
    /// edges with `none` at an island. Any other combination is a caller bug and throws `storeInvariant`
    /// before anything is written. A sync timeline's `prev_batch` is recorded as a page boundary at most every
    /// `spacing.items` main items (`PageBoundaries`; production keeps the standard 100).
    package static func apply(
        _ batch: ServerOrderedBatch, at site: MergeSite, evidence: ContinuityEvidence, spacing: PageBoundarySpacing = .standard,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) -> MergeOutcome {
        let plan = try MergePlan(site: site, edges: batch.edges, evidence: evidence)
        let roomNid = try txn.intern(batch.room)
        let slots = TimelineSlots(room: batch.room, roomNid: roomNid)
        var run = MergeRun(slots: slots, meta: try slots.meta(txn), arrival: batch.arrival)
        let entries = try run.resolve(batch.events, &txn)
        switch plan {
        case .liveEnd(let edges, let evidence):
            try run.mergeAtLiveEnd(entries, batch: batch, edges: edges, evidence: evidence, &txn)
            if let prevBatch = edges.prevBatch {
                try PageBoundaries.recordSyncBatch(batch, prevBatch: prevBatch, slots: slots, spacing: spacing, in: &txn)
            }
        case .gap(let gap, let direction, let page):
            guard let position = try slots.position(ofGap: gap, txn) else {
                return .siteGone(gap)
            }
            try run.mergeIntoGap(entries, site: GapSite(gap: gap, position: position, direction: direction, page: page), &txn)
            if case .backward = direction, let end = page.end {
                try PageBoundaries.recordPage(batch, end: end, slots: slots, in: &txn)
            }
        case .island(let edges):
            try run.mergeAsIsland(entries, batch: batch, edges: edges, &txn)
        }
        return .applied(run.report)
    }

    /// The room's live end as `room_meta` records it, for `ContinuityEvidence.ofSync`.
    package static func liveEnd(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> RoomLiveEnd {
        guard case .interned(let roomNid) = try txn.lookup(room) else {
            return .sealed
        }
        return try TimelineSlots(room: room, roomNid: roomNid).meta(txn).liveEnd
    }
}

/// A site with the edges and evidence it was validated with.
enum MergePlan {
    /// The live end of a sync timeline.
    case liveEnd(SyncTimelineEdges, LiveEndEvidence)
    /// A gap with the page's `end` and bound.
    case gap(GapID, PaginationDirection, PageEdges)
    /// A new island.
    case island(ContextEdges)

    /// Pairs a site with its edges and evidence, refusing combinations no caller may produce.
    init(site: MergeSite, edges: BatchEdges, evidence: ContinuityEvidence) throws(StoreFailure) {
        switch (site, edges, evidence) {
        case (.liveEnd, .sync(let edges), .streamContinuous):
            self = .liveEnd(edges, .streamContinuous)
        case (.liveEnd, .sync(let edges), .none):
            self = .liveEnd(edges, .none)
        case (.gap(let gap, let direction), .page, .paginationResponse(let end, let bound)):
            self = .gap(gap, direction, PageEdges(end: end, bound: bound))
        case (.island, .context(let edges), .none):
            self = .island(edges)
        case (.liveEnd, _, _), (.gap, _, _), (.island, _, _):
            throw TimelineSlots.invariant("merge site, batch edges and continuity evidence disagree")
        }
    }
}

/// The evidence a live-end merge can carry.
enum LiveEndEvidence {
    /// The batch continues the live end.
    case streamContinuous
    /// Only overlap can join it.
    case none
}

/// The tokens of a `/messages` response that decide the fate of its gap.
struct PageEdges {
    /// `end`, present iff sent.
    let end: PaginationToken?
    /// Whether the request carried `to`.
    let bound: PaginationBound
}

/// A gap site as found at the start of the merge.
struct GapSite {
    /// The gap.
    let gap: GapID
    /// Its item's position before the merge.
    let position: SlotPosition
    /// The direction of the page.
    let direction: PaginationDirection
    /// The page's tokens.
    let page: PageEdges
}

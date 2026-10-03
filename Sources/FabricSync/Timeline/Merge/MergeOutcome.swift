package import FabricStore

/// What one `TimelineMerge.apply` did (DC 7.3).
package enum MergeOutcome: Sendable, Equatable {
    /// The batch was merged.
    case applied(MergeReport)
    /// The site gap no longer exists (another demand closed or coalesced it); nothing was written, and the
    /// caller reports `discardedStale` (backbone 6.3, DC 7.4).
    case siteGone(GapID)
}

/// The placements and gap changes of one merge, in the order they happened.
///
/// `placedInMain` is the base of `LedgerReadModel.placedInMain` (DC 21.1, PN 1.7.3): an event enters a room's
/// main sequence at most once (an event keeps its slot for life and an island is folded into main once), so
/// every event appears here in exactly one merge of the store's life, whichever writer placed it.
package struct MergeReport: Sendable, Equatable {
    /// Events that entered the main sequence, in their new order.
    package let placedInMain: [PlacedInMain]
    /// Events newly placed in an island.
    package let placedInIslands: [EventNid]
    /// Gap rows created, and island gaps that entered main.
    package let gapsPlaced: [PlacedGap]
    /// Gaps deleted because they became adjacent to an older gap, which survives under its own ID.
    package let gapsCoalesced: [GapCoalescence]
    /// Gaps deleted because the batch proved the events on both sides contiguous, or replaced by a boundary.
    package let gapsClosed: [GapID]
    /// Boundaries placed.
    package let boundariesPlaced: [TimelineBoundary]
    /// The live end after a `liveEnd` merge; `unchanged` for the other sites.
    package let liveEnd: LiveEndChange
}

/// One event that entered a main sequence.
package struct PlacedInMain: Sendable, Equatable {
    /// The event.
    package let event: EventNid
    /// Its key in main, compared by PN with the room's notification horizon.
    package let order: OrderKey
    /// How it got there (diagnostic only; eligibility never depends on it, PN 1.7.3).
    package let route: MainPlacementRoute
}

/// How an event entered main.
package enum MainPlacementRoute: Sendable, Equatable {
    /// Inserted from the batch.
    case inserted
    /// Moved from an island that the batch joined to main.
    case foldedFromIsland
}

/// A gap that a merge placed in a sequence.
package struct PlacedGap: Sendable, Equatable {
    /// The gap.
    package let gap: GapID
    /// Its key.
    package let order: OrderKey
    /// The sequence's role.
    package let role: SequenceRole
    /// Whether the row is new or came from an island.
    package let route: GapPlacementRoute
}

/// How a placed gap got where it is.
package enum GapPlacementRoute: Sendable, Equatable {
    /// A new row.
    case created
    /// An island's gap that moved into main with its island.
    case foldedFromIsland
}

/// Two gaps that became one (DC 7.3): PN re-points the deleted gap's work to the survivor (PN 1.7.7).
package struct GapCoalescence: Sendable, Equatable {
    /// The older gap, which keeps its ID.
    package let survivor: GapID
    /// The newer gap, deleted.
    package let deleted: GapID
}

/// The live end after a merge (DC 6.8).
package enum LiveEndChange: Sendable, Equatable {
    /// Not a `liveEnd` merge.
    case unchanged
    /// The batch was proven to continue the live end.
    case continued(RoomLiveEnd)
    /// The batch was not proven contiguous: a gap or boundary was recorded (or an existing gap took it), and
    /// `live_gap_seq` moved on.
    case broken(RoomLiveEnd)
}

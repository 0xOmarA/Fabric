package import FabricCore
package import FabricProtocol

/// What the normaliser needs to know about the request a response answers (DC 6.4): how it relates to the stored
/// stream, what kind of snapshot its state blocks are, the timeline limit it asked for, whose own membership and
/// receipts are whose, and in which order its rooms are applied.
///
/// ```swift
/// let frame = ResponseFrame(continuity: .incremental(since: token), scope: .delta, timelineLimit: limit,
///                           account: me, ordering: .received, budget: .standard)
/// ```
package struct ResponseFrame: Sendable, Equatable {
    /// `since` for an incremental request, or the start of a stream.
    package let continuity: SyncContinuity
    /// The kind of state blocks the request asked for.
    package let scope: ResponseScope
    /// The timeline limit of the request's filter.
    package let timelineLimit: TimelineLimit
    /// The account: its member event is the own membership, its receipts are own receipts.
    package let account: UserId
    /// The order rooms are applied in.
    package let ordering: RoomOrdering
    /// The transaction bounds.
    package let budget: SegmentBudget

    /// A frame from its parts.
    package init(
        continuity: SyncContinuity, scope: ResponseScope, timelineLimit: TimelineLimit, account: UserId, ordering: RoomOrdering,
        budget: SegmentBudget
    ) {
        self.continuity = continuity
        self.scope = scope
        self.timelineLimit = timelineLimit
        self.account = account
        self.ordering = ordering
        self.budget = budget
    }

    /// The scope of a joined or left room's state block in this response.
    var blockScope: SnapshotScope {
        switch scope {
        case .delta: .delta
        case .complete(let selection): .complete(types: selection)
        }
    }
}

/// What a request's state blocks are (DC 6.2 filters, 6.6).
package enum ResponseScope: Sendable, Equatable {
    /// An incremental request: every block is a delta, and absence says nothing.
    case delta
    /// A request without `since` (skeleton or bootstrap chunk): every block is complete for the selection.
    case complete(StateTypeSelection)
}

/// The order a response's rooms are applied in (DC 6.5 "Activity order at bootstrap").
package enum RoomOrdering: Sendable, Equatable {
    /// The order the server wrote them in; any order is correct for an incremental response.
    case received
    /// Most active first: by the latest timeline event's `origin_server_ts` clamped to the response's receipt time
    /// on the homeserver's clock (when the response carried a `Date`), then by room ID, so the room list renders
    /// each committed skeleton segment most active first and a forged future timestamp cannot jump the queue.
    case activityRank(receivedAt: Knowledge<ServerInstant>)
    /// Only these rooms, in this order (a bootstrap chunk's rooms by plan priority, the skeleton's activity order): a
    /// room of the response not listed is not applied, and a listed room the response lacks is skipped.
    case chosen([RoomId])
}

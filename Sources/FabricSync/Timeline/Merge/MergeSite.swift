package import FabricCore
internal import FabricProtocol

/// Where a batch belongs according to the request that produced it (DC 7.3).
package enum MergeSite: Sendable, Equatable {
    /// After the main sequence's live end. Only a sync response's room timeline is merged here, because only it
    /// is the newest contiguous run as of the transaction applying it (attacks R2-INTEGRITY-01, R3-INTEGRITY-02).
    case liveEnd
    /// Inside a gap: from its newer side going back (`dir=b`) or from its older side going forward (`dir=f`).
    case gap(GapID, PaginationDirection)
    /// A new island around a focus event (`/context`, a permalink, a search hit).
    case island(focus: EventId)
}

/// What proves that a batch continues its site; `limited` alone never does (C21, DC 7.3).
package enum ContinuityEvidence: Sendable, Equatable {
    /// The room's live end is continuous with this stream epoch, the batch is not limited, and it holds fewer
    /// events than the requested limit.
    case streamContinuous
    /// Nothing proves contiguity; only overlap by event ID can join the batch.
    case none
    /// A pagination response: closure if it overlaps, or if `to` was set and `end` is absent.
    case paginationResponse(end: PaginationToken?, bound: PaginationBound)

    /// The evidence of one room's sync timeline: the one place `limited` is read (DC 6.4, 7.3).
    ///
    /// `limited: false` and an absent flag both count as "not limited" only when the batch also holds fewer
    /// events than the limit: a batch of exactly `requestedLimit` events may have been cut whatever the flag
    /// says (a proxy can rewrite it, C21), so it proves nothing. A room whose live end is sealed, or continuous
    /// in an older epoch, proves nothing either.
    package static func ofSync(_ edges: SyncTimelineEdges, eventCount: Int, liveEnd: RoomLiveEnd) -> ContinuityEvidence {
        let flagSaysWhole: Bool =
            switch edges.limited {
            case .limited: false
            case .notLimited, .absent: true
            }
        let continuousInEpoch: Bool =
            switch liveEnd {
            case .continuous(let epoch): epoch == edges.epoch
            case .sealed: false
            }
        return flagSaysWhole && continuousInEpoch && eventCount < edges.requestedLimit.count ? .streamContinuous : .none
    }
}

/// Whether a pagination request carried a `to` token.
package enum PaginationBound: Sendable, Equatable {
    /// `to` was set (the gap's other side).
    case toBounded
    /// No `to`.
    case unbounded
}

/// A room's live end as `room_meta` records it (DC 6.8).
package enum RoomLiveEnd: Sendable, Equatable {
    /// Continuous with the stream of this continuity epoch.
    case continuous(epoch: Int64)
    /// Closed by a gap, or not following the stream (left, continuity loss, quarantine).
    case sealed
}

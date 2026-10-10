package import FabricAPI
package import FabricCore
internal import FabricJSON
internal import FabricProtocol
package import FabricStore

/// Stores one page of server search results (DC 7.5, 14.9): each result with its context (`event_context`, 3 events
/// before and after) is merged as `MergeSite.island(focus:)` with `Arrival.serverSearch`, all of the page in one
/// `.pagination(trace, .focus)` commit, where `SearchIndex` indexes the events inline. Opening a result then finds it
/// placed (`ContextLoader` serves a placed event without a request) and the next local query finds its text.
///
/// The merge is `ContextLoader`'s: an island bounded by the context's `start` and `end` tokens, or, where the result or
/// its context overlaps stored events (main, another island, an earlier result of the same page), folded into their
/// sequence, so the page never duplicates an event. A result of a room the request did not name, or one without a valid
/// envelope, is left out: a broken or hostile server cannot place events in a room nobody searched (C47).
///
/// ```swift
/// let islands = ServerSearchIslands(writer: writer, settlement: settlement, time: time)
/// let stored = try await islands.store(received.value.searchCategories.roomEvents?.results ?? [], receivedAt: received.receivedAt,
///                                      rooms: Set(request.rooms), trace: trace)
/// ```
package struct ServerSearchIslands: Sendable {
    /// The writer of the page's commit.
    private let writer: FencedWriter
    /// The follow-up writes of placed events (receipts, bundles, redactions, decryption).
    private let settlement: FetchedEventSettlement
    /// The process's clocks: the commit's `now` is their continuous reading (backbone 3.7).
    private let time: TimeSource

    /// Islands written through `writer`, settled by `settlement`, committing on `time`'s continuous clock.
    package init(writer: FencedWriter, settlement: FetchedEventSettlement, time: TimeSource) {
        self.writer = writer
        self.settlement = settlement
        self.time = time
    }

    /// Merges every result of `results` whose room is in `rooms`, with its context, in one commit; returns the stored
    /// results in the server's order.
    package func store(
        _ results: [SearchResponseSearchCategoriesRoomEventsResults], receivedAt: ContinuousClock.Instant, rooms: Set<RoomId>, trace: TraceID
    ) async throws(StoreFailure) -> [StoredSearchResult] {
        var islands: [SearchResultIsland] = []
        for item in results {
            if let island = try SearchResultIsland(item, rooms: rooms) {
                islands.append(island)
            }
        }
        guard !islands.isEmpty else {
            return []
        }
        let settlement = self.settlement
        let pending = islands
        let context = CommitContext(attention: .none, now: time.continuousNow, receivedAt: receivedAt)
        _ = try await writer.write(.pagination(trace, .focus), context: context) { txn throws(StoreFailure) in
            for island in pending {
                try txn.isolated(.room(island.result.room)) { txn throws(StoreFailure) in
                    let outcome = try TimelineMerge.apply(island.batch, at: .island(focus: island.result.event), evidence: .none, in: &txn)
                    try settlement.afterMerge(outcome, of: island.sorted, members: [], in: &txn)
                }
            }
        }
        return islands.map(\.result)
    }
}

/// One result a server search stored.
package struct StoredSearchResult: Sendable, Equatable {
    /// The event.
    package let event: EventId
    /// Its room.
    package let room: RoomId
    /// Its `origin_server_ts` in milliseconds as the server sent it (search orders by it after clamping).
    package let originServerTimestamp: Int64
}

/// One result and its context, sorted into a batch an island merge places.
private struct SearchResultIsland: Sendable {
    /// The result.
    let result: StoredSearchResult
    /// The result and its context, oldest first.
    let sorted: ReceivedRoomEvents
    /// The batch with the context's edges.
    let batch: ServerOrderedBatch

    /// The island of `item`, or nil when it has no valid event or names a room outside `rooms`.
    init?(_ item: SearchResponseSearchCategoriesRoomEventsResults, rooms: Set<RoomId>) throws(StoreFailure) {
        guard let received = item.result, case .valid(let event, _) = received.event, rooms.contains(event.room) else {
            return nil
        }
        let context = item.context
        let ordered = (context?.eventsBefore ?? []).reversed() + [received] + (context?.eventsAfter ?? [])
        let sorted = ReceivedRoomEvents(ordered, room: event.room, wireOrder: .oldestFirst, arrival: .serverSearch)
        let edges = ContextEdges(start: context?.start.flatMap { try? PaginationToken($0) }, end: context?.end.flatMap { try? PaginationToken($0) })
        result = StoredSearchResult(event: event.eventId, room: event.room, originServerTimestamp: event.originServerTimestamp.milliseconds)
        self.sorted = sorted
        batch = try sorted.batch(edges: .context(edges))
    }
}

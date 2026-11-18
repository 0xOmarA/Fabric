package import FabricAPI
package import FabricCore
package import FabricJSON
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

    /// The activity the work of a page runs under (the requests for its senders' member events).
    package var activity: Activity {
        time.activity
    }

    /// Merges every result of `results` whose room is in `rooms`, with its context, in one commit; returns the stored
    /// results in the server's order.
    package func store(
        _ results: [SearchResponseSearchCategoriesRoomEventsResults], receivedAt: ContinuousClock.Instant, rooms: Set<RoomId>, trace: TraceID
    ) async throws(StoreFailure) -> [StoredSearchResult] {
        try await storeNaming(results, receivedAt: receivedAt, rooms: rooms, trace: trace).results
    }

    /// `store(_:receivedAt:rooms:trace:)`, which also keeps the profiles the server gave the results' senders
    /// (`profile_info`, asked for with `include_profile`) as display knowledge, and says which results' senders this
    /// Mac still cannot name: a sender known only from history would otherwise show as their Matrix ID on their result
    /// (owner report R14). A profile is the sender's as of the result: a newer member event of theirs, from a page or a
    /// lookup, is never replaced by it (`MemberProfileUpsert`); a current member keeps the room's name for them.
    package func storeNaming(
        _ results: [SearchResponseSearchCategoriesRoomEventsResults], receivedAt: ContinuousClock.Instant, rooms: Set<RoomId>, trace: TraceID
    ) async throws(StoreFailure) -> StoredSearchPage {
        var islands: [SearchResultIsland] = []
        for item in results {
            if let island = try SearchResultIsland(item, rooms: rooms) {
                islands.append(island)
            }
        }
        guard !islands.isEmpty else {
            return StoredSearchPage(results: [], unnamed: [])
        }
        let settlement = self.settlement
        let pending = islands
        let context = CommitContext(attention: .none, now: time.continuousNow, receivedAt: receivedAt)
        let unnamed = try await writer.write(.pagination(trace, .focus), context: context) { txn throws(StoreFailure) -> [ServerSearchSender] in
            for island in pending {
                try txn.isolated(.room(island.result.room)) { txn throws(StoreFailure) in
                    let outcome = try TimelineMerge.apply(island.batch, at: .island(focus: island.result.event), evidence: .none, in: &txn)
                    try settlement.afterMerge(outcome, of: island.sorted, members: [], in: &txn)
                    try SearchSenderProfiles.record(island.profiles, at: island.result.event, room: island.result.room, in: &txn)
                }
            }
            var unnamed: [ServerSearchSender] = []
            for island in pending {
                let sender = ServerSearchSender(room: island.result.room, user: island.result.sender)
                if !unnamed.contains(sender), try !SearchSenderProfiles.names(sender, in: txn) {
                    unnamed.append(sender)
                }
            }
            return unnamed
        }.value
        return StoredSearchPage(results: islands.map(\.result), unnamed: unnamed)
    }

    /// Keeps `answers`, the member events of results' senders as the server holds them now (`GET .../state/m.room.member/
    /// {user}`), as display knowledge, in one commit: their content, with no event, as a sender's lookup keeps one.
    package func recordCurrent(_ answers: [ServerSearchSenderAnswer], receivedAt: ContinuousClock.Instant, trace: TraceID) async throws(StoreFailure) {
        guard !answers.isEmpty else {
            return
        }
        let context = CommitContext(attention: .none, now: time.continuousNow, receivedAt: receivedAt)
        _ = try await writer.write(.pagination(trace, .focus), context: context) { txn throws(StoreFailure) in
            for answer in answers {
                try SearchSenderProfiles.recordCurrent(answer, in: &txn)
            }
        }
    }
}

/// What one page of server search results stored.
package struct StoredSearchPage: Sendable, Equatable {
    /// The stored results, in the server's order.
    package let results: [StoredSearchResult]
    /// The results' senders this Mac cannot name yet (no member of the room, no stored member event), each once.
    package let unnamed: [ServerSearchSender]
}

/// A sender in a room.
package struct ServerSearchSender: Sendable, Hashable {
    /// The room.
    package let room: RoomId
    /// The sender.
    package let user: UserId

    /// `user` in `room`.
    package init(room: RoomId, user: UserId) {
        self.room = room
        self.user = user
    }
}

/// The server's member event of a search result's sender now.
package struct ServerSearchSenderAnswer: Sendable {
    /// The sender.
    package let sender: ServerSearchSender
    /// The answer: the event (`format=event`) or its content alone.
    package let value: JSONValue

    /// The answer `value` for `sender`.
    package init(sender: ServerSearchSender, value: JSONValue) {
        self.sender = sender
        self.value = value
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
    /// Its sender.
    package let sender: UserId
}

/// One result and its context, sorted into a batch an island merge places.
private struct SearchResultIsland: Sendable {
    /// The result.
    let result: StoredSearchResult
    /// The result and its context, oldest first.
    let sorted: ReceivedRoomEvents
    /// The batch with the context's edges.
    let batch: ServerOrderedBatch
    /// The profiles the server gave the senders of the result and its context.
    let profiles: [SearchProfile]

    /// The island of `item`, or nil when it has no valid event or names a room outside `rooms`.
    init?(_ item: SearchResponseSearchCategoriesRoomEventsResults, rooms: Set<RoomId>) throws(StoreFailure) {
        guard let received = item.result, case .valid(let event, _) = received.event, rooms.contains(event.room) else {
            return nil
        }
        let context = item.context
        let ordered = (context?.eventsBefore ?? []).reversed() + [received] + (context?.eventsAfter ?? [])
        let sorted = ReceivedRoomEvents(ordered, room: event.room, wireOrder: .oldestFirst, arrival: .serverSearch)
        let edges = ContextEdges(start: context?.start.flatMap { try? PaginationToken($0) }, end: context?.end.flatMap { try? PaginationToken($0) })
        result = StoredSearchResult(
            event: event.eventId, room: event.room, originServerTimestamp: event.originServerTimestamp.milliseconds, sender: event.sender)
        profiles = (context?.profileInfo?.entries ?? [:]).compactMap { key, value in
            (try? UserId(key.rawValue)).map { SearchProfile(user: $0, name: value.displayname, avatar: value.avatarUrl) }
        }
        self.sorted = sorted
        batch = try sorted.batch(edges: .context(edges))
    }
}

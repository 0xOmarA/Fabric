package import FabricCore
package import FabricStore
package import FabricSync

/// Where a timeline asks DC for history (DC 7.4): the account's `PaginationController`. Views express demand
/// through the model and never call the network from layout (timeline mode 6); one request per direction is in
/// flight at a time, and an offline request waits at the coordinator's gate, so an offline scroll issues none
/// (C75).
///
/// Demands are owner work. One made while another process owns the account answers `ownershipLost`, and a demand no
/// scroll repeats (a focused event, a jump to date, a thread's first open) waits in the model, shown as waiting, until
/// `untilOwned()` returns, then asks once more (ES 1.3.7 "owner-only demands ... run once as soon as the app owns").
nonisolated package protocol PaginationRequesting: Sendable {
    /// Runs `demand` and reports how it ended; the pages themselves arrive as commits.
    func paginate(_ demand: PaginationDemand) async -> PaginationResult
    /// Returns once this process owns the account, at once when it does, or when the calling task is cancelled.
    func untilOwned() async
    /// The person's Try Again on `gap` after its last request failed: the next demand for it asks the server at once
    /// instead of waiting out the retry policy's delay.
    func retryNow(_ gap: HistoryGap) async
}

extension PaginationRequesting {
    /// A source that is always the owner's (a controller, a stand-in) never waits.
    package func untilOwned() async {}

    /// A source with no retry delays has nothing to forget.
    package func retryNow(_ gap: HistoryGap) async {}
}

/// The account's pagination controller serves timelines.
extension PaginationController: PaginationRequesting {
    /// Forgets `gap`'s retry instant.
    package func retryNow(_ gap: HistoryGap) async {
        switch gap {
        case .room(let room): forgetRetryWait(of: room)
        case .thread(let thread): forgetThreadRetryWait(of: thread)
        }
    }
}

/// Where a timeline reads the room's outgoing items (DC 7.7, 12.3): this process's submissions, unimported inbox
/// rows and the store's `outgoing` rows, merged by transaction (`OutgoingRepository`).
nonisolated package protocol EchoSource: Sendable {
    /// The outgoing items of `room`, in display order.
    func echoes(in room: RoomId) async throws(StoreFailure) -> [OutgoingItem]

    /// The events the store placed `transactions` of `room` as, read at one store version: an item that left the
    /// outgoing rows because its event came back (`OutgoingReconciliation`) is placed; one deleted unsent is not.
    func placed(_ transactions: Set<TransactionId>, in room: RoomId) async throws(StoreFailure) -> PlacedSends
}

extension EchoSource {
    /// A source that never says a send was placed: every item that leaves it leaves its row at once.
    package func placed(_ transactions: Set<TransactionId>, in room: RoomId) async throws(StoreFailure) -> PlacedSends {
        PlacedSends(events: [:], version: nil)
    }
}

/// The events a timeline's vanished sends were placed as, and the store version they were read at; nil for a source
/// that reads no store.
nonisolated package struct PlacedSends: Sendable, Equatable {
    /// The event of each placed transaction.
    package let events: [TransactionId: EventId]
    /// The version they were read at.
    package let version: StoreVersion?

    /// Sends placed as `events`, read at `version`.
    package init(events: [TransactionId: EventId], version: StoreVersion?) {
        self.events = events
        self.version = version
    }
}

/// The account's outgoing repository serves timelines.
extension OutgoingRepository: EchoSource {
    /// Every outgoing item of `room`.
    nonisolated package func echoes(in room: RoomId) async throws(StoreFailure) -> [OutgoingItem] {
        try await items(in: room)
    }

    /// The events the store placed `transactions` as.
    nonisolated package func placed(_ transactions: Set<TransactionId>, in room: RoomId) async throws(StoreFailure) -> PlacedSends {
        let read = try await placedEvents(of: transactions)
        return PlacedSends(events: read.value, version: read.version)
    }
}

/// Where a view asks for an event it references but the store lacks (DC 8.6, 8.8): a reply's target, a thread's root.
/// The account's `EventLoader` answers; a found event is stored unplaced and reaches the view as a commit, a 404 or
/// 403 is remembered in `event_fetch`, so the view reads the outcome from the store like any other row. Views ask
/// from their models after a frame was applied, never from layout or a read, so nothing on the first-frame path
/// waits for a fetch (Law 13).
nonisolated package protocol EventFetching: Sendable {
    /// Fetches `event` of `room` unless the store already answers for it, and reports how the load ended.
    func fetch(_ event: EventId, in room: RoomId) async -> EventLoad
    /// Asks the server once for each of `people`, mentioned in `room` and unknown to the store, for their member event
    /// or else their profile, and keeps the answer as display knowledge, so their pills read their names.
    func resolveMentioned(_ people: [UserId], in room: RoomId) async
}

extension EventFetching {
    /// A source that fetches no person.
    package func resolveMentioned(_ people: [UserId], in room: RoomId) async {}
}

/// The account's loader serves views; each fetch is a trace of its own.
extension EventLoader: EventFetching {
    /// Loads `event` of `room` under a new trace.
    package func fetch(_ event: EventId, in room: RoomId) async -> EventLoad {
        await load(event, in: room, trace: .random())
    }

    /// Resolves `people` under a new trace.
    package func resolveMentioned(_ people: [UserId], in room: RoomId) async {
        await resolveMentioned(people, in: room, trace: .random())
    }
}

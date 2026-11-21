package import FabricCore
package import FabricStore

/* Declared here, beside the type that conforms, not in FabricPresentation: a conformance of another module's type is
   an extension of it, and every declaration edit in the extending module then recompiles every file that uses the type. */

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
    /// Repeats a read the user asked to retry, after any active loader backoff.
    func retry(_ event: EventId, in room: RoomId) async -> EventLoad
    /// Asks, once, the account's own homeserver for the member state in `room` of each of `people`, mentioned in a
    /// shown row and unknown to the store, so their pills read their names (`EventLoader.resolveMentioned`).
    func resolveMentioned(_ people: [UserId], in room: RoomId) async
}

extension EventFetching {
    /// A source without a retry cache simply reads again.
    package func retry(_ event: EventId, in room: RoomId) async -> EventLoad {
        await fetch(event, in: room)
    }

    /// A source that asks for no person.
    package func resolveMentioned(_ people: [UserId], in room: RoomId) async {}
}

/// The account's loader serves views; each fetch is a trace of its own.
extension EventLoader: EventFetching {
    /// Loads `event` of `room` under a new trace.
    package func fetch(_ event: EventId, in room: RoomId) async -> EventLoad {
        await load(event, in: room, trace: .random())
    }

    /// Repeats the read once the loader can ask the server again.
    package func retry(_ event: EventId, in room: RoomId) async -> EventLoad {
        await load(event, in: room, trace: .random(), waitsForRetry: true)
    }

    /// Resolves `people` under a new trace.
    package func resolveMentioned(_ people: [UserId], in room: RoomId) async {
        await resolveMentioned(people, in: room, trace: .random())
    }
}

package import FabricAPI
package import FabricCore
internal import FabricProtocol
package import FabricStore

/// Focused views (DC 7.5): a permalink, a search hit or a date opens the room around one event.
///
/// An event already placed in any sequence of the room is served from the store without a request, so opening
/// the same permalink again costs nothing. Otherwise `GET /rooms/{roomId}/context/{eventId}` (limit 20, lazily
/// loaded members) is merged as `MergeSite.island(focus:)`: a new island bounded by gaps on both sides (the
/// `start` and `end` tokens), or, when the result overlaps stored events, folded into their sequence. The
/// focused window then pages forward through the island's newer gap until a page reaches an event of main,
/// which folds the island into main (timeline mode 8). A date (`/timestamp_to_event`) resolves to an event
/// first. Concurrent openings of one event share one request.
///
/// ```swift
/// switch await loader.focus(on: event, in: room, trace: .random()) {
/// case .placed(let placement): window.center(on: event, in: placement.role)
/// case .notFound, .forbidden, .unavailable, .storeFailed: showPlaceholder()
/// }
/// ```
package actor ContextLoader {
    /// The coordinator.
    private let sender: any RequestSender
    /// The account the requests are sent for.
    private let scope: RequestScope
    /// The store's readers.
    private let readers: ReaderPool
    /// The writer of island commits.
    private let writer: FencedWriter
    /// The follow-up writes of placed events.
    private let settlement: FetchedEventSettlement
    /// The `limit` of a context request.
    private let limit: Int64
    /// The process's clocks: every commit's `now` is their continuous reading (backbone 3.7).
    private let time: TimeSource
    /// Openings in flight, by room and event.
    private var flights = SingleFlight<FocusKey, FocusResult>()

    /// A loader for `account`'s store, committing on `time`'s continuous clock.
    package init(
        sender: any RequestSender, account: AccountKey, readers: ReaderPool, writer: FencedWriter, settlement: FetchedEventSettlement, time: TimeSource
    ) {
        self.sender = sender
        scope = .account(account)
        self.readers = readers
        self.writer = writer
        self.settlement = settlement
        self.time = time
        limit = 20
    }

    /// Where `event` is placed, fetching its context when it is not placed yet.
    package func focus(on event: EventId, in room: RoomId, trace: TraceID) async -> FocusResult {
        let key = FocusKey(room: room, event: event)
        guard case .leading = flights.lead(key) else {
            return await TrackedContinuation.wait { flights.wait(for: key, $0) }
        }
        let result = await load(event, in: room, trace: trace)
        flights.finish(key, with: result)
        return result
    }

    /// The event nearest to `instant` in `direction` (`/timestamp_to_event`), focused like a permalink.
    package func focus(at instant: ServerInstant, direction: PaginationDirection, in room: RoomId, trace: TraceID) async -> FocusResult {
        let request = GetEventByTimestamp(roomId: room, ts: instant.milliseconds, dir: direction == .backward ? .b : .f)
        do {
            let found = try await sender.read(request, scope: scope, options: ReadOptions(base: SendOptions(priority: .userInitiated, trace: trace)))
            return await focus(on: found.value.eventId, in: room, trace: trace)
        } catch {
            return FocusResult(failure: error)
        }
    }

    /// Serves a placed event, or fetches and merges its context.
    private func load(_ event: EventId, in room: RoomId, trace: TraceID) async -> FocusResult {
        do {
            if let placement = try await readers.read({ snapshot throws(StoreFailure) in try Self.placement(of: event, in: room, snapshot) }).value {
                return .placed(placement)
            }
        } catch {
            return .storeFailed(error)
        }
        let received: Received<GetEventContextResponse>
        do {
            received = try await sender.read(
                GetEventContext(roomId: room, eventId: event, limit: limit, filter: "{\"lazy_load_members\":true}"), scope: scope,
                options: ReadOptions(base: SendOptions(priority: .userInitiated, trace: trace)))
        } catch {
            return FocusResult(failure: error)
        }
        do {
            return try await merge(received, focus: event, in: room, trace: trace)
        } catch {
            return .storeFailed(error)
        }
    }

    /// Merges a context response as an island in one `.pagination(trace, .focus)` commit.
    private func merge(_ received: Received<GetEventContextResponse>, focus: EventId, in room: RoomId, trace: TraceID) async throws(StoreFailure)
        -> FocusResult
    {
        let response = received.value
        let ordered = (response.eventsBefore ?? []).reversed() + (response.event.map { [$0] } ?? []) + (response.eventsAfter ?? [])
        let sorted = ReceivedRoomEvents(ordered, room: room, wireOrder: .oldestFirst, arrival: .context)
        guard sorted.ids.contains(focus) else {
            return .notFound
        }
        let edges = ContextEdges(start: response.start.flatMap { try? PaginationToken($0) }, end: response.end.flatMap { try? PaginationToken($0) })
        let batch = try sorted.batch(edges: .context(edges))
        let settlement = self.settlement
        let context = CommitContext(attention: .none, now: time.continuousNow, receivedAt: received.receivedAt)
        return try await writer.write(.pagination(trace, .focus), context: context) { txn throws(StoreFailure) in
            let outcome = try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                let outcome = try TimelineMerge.apply(batch, at: .island(focus: focus), evidence: .none, in: &txn)
                try settlement.afterMerge(outcome, of: sorted, members: response.state ?? [], in: &txn)
                return outcome
            }
            guard case .applied = outcome, let placement = try Self.placement(of: focus, in: room, txn) else {
                return .notFound
            }
            return .placed(placement)
        }.value
    }

    /// Where `event` sits in `room`, if it is placed.
    private static func placement<T: RoomStateQuerying & ~Copyable>(of event: EventId, in room: RoomId, _ store: borrowing T)
        throws(StoreFailure) -> FocusPlacement?
    {
        guard case .interned(let roomNid) = try store.lookup(room), case .interned(let reference) = try lookupEvent(event, in: store),
            reference.container == roomNid, let position = try store.query(ItemPositionQuery.ofEvent, reference.nid.value).first
        else {
            return nil
        }
        return FocusPlacement(event: event, sequence: position.sequence, role: position.role)
    }

    /// An event's interning in a snapshot or a transaction.
    private static func lookupEvent<T: RoomStateQuerying & ~Copyable>(_ event: EventId, in store: borrowing T) throws(StoreFailure)
        -> InternLookup<EventReference>
    {
        guard let row = try store.query(EventReferenceQuery.byID, event.rawValue).first else {
            return .notInterned
        }
        return .interned(row)
    }
}

/// Where a focused event is placed.
package struct FocusPlacement: Sendable, Equatable {
    /// The event.
    package let event: EventId
    /// The sequence holding it.
    package let sequence: SequenceID
    /// Main, or an island not yet joined to main.
    package let role: SequenceRole
}

/// What opening a focused view found.
package enum FocusResult: Sendable, Equatable {
    /// The event is placed (now or already).
    case placed(FocusPlacement)
    /// The server does not have the event, or it is not in the room.
    case notFound
    /// The server refused it (history visibility).
    case forbidden
    /// The request failed; retried by the view.
    case unavailable(FailureClass)
    /// The store could not be read or written.
    case storeFailed(StoreFailure)

    /// The result of a failed request.
    init(failure: NetworkFailure) {
        switch failure {
        case .rejected(.notFound, _): self = .notFound
        case .rejected(.forbidden, _): self = .forbidden
        case .rejected, .connectivity, .outcomeUnknown, .rateLimited, .serverUnavailable, .authentication, .interactiveAuthRequired,
            .protocolViolation, .cancelled, .localFault:
            self = .unavailable(failure.failureClass ?? .outcomeUnknown)
        }
    }
}

/// One opening: a room and an event.
private struct FocusKey: Hashable, Sendable {
    /// The room.
    let room: RoomId
    /// The event.
    let event: EventId
}

/// Finds an event's interning by its ID.
enum EventReferenceQuery: StoreQuery {
    /// By event ID.
    case byID

    /// The event ID text.
    typealias Bindings = String
    /// The interning.
    typealias Row = EventReference

    /// The SQL.
    var sql: StaticString { "SELECT event_nid, room_nid FROM event_ref WHERE event_id = ?1" }
    /// `datacore`.
    var module: SchemaModuleID { .dataCore }
    /// Once per lookup.
    var heat: StatementHeat { .hot }
}

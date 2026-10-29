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
/// first (`event(at:direction:in:trace:)`), which the pagination controller places as it is (`place(_:in:trace:)`, an
/// edit not resolved) and centres the nearest message from (DC 9.9).
/// Concurrent openings of one event share one request.
///
/// A link may name an edit (`event_replacements.md`, "Permalinks"): the view shows the original with its newest
/// text. The edit's cleartext `m.relates_to` in the relations index (an encrypted edit's relation is cleartext too)
/// names the original, so a stored edit focuses its original, and an edit `/context` brought is resolved the same way
/// after its island is merged, the original then served from the store or fetched like any other event. The
/// placement names the event to centre on, which is the original for an edit.
///
/// ```swift
/// switch await loader.focus(on: event, in: room, trace: .random()) {
/// case .placed(let placement): window.center(on: placement.event, in: placement.role)
/// case .notFound, .forbidden, .unavailable, .storeFailed: timeline.showFocusFailure()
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

    /// Where `event` is placed, fetching its context when it is not placed yet; an edit resolves to its original.
    package func focus(on event: EventId, in room: RoomId, trace: TraceID) async -> FocusResult {
        await open(event, in: room, trace: trace, edits: .resolve)
    }

    /// Where `event` itself is placed, fetching its context when it is not placed yet; an edit is placed as it is, never
    /// resolved to its original. A jump to date scans from the event `/timestamp_to_event` named (DC 9.9): an edit sent
    /// after the instant must not move the scan back to an original sent before it.
    package func place(_ event: EventId, in room: RoomId, trace: TraceID) async -> FocusResult {
        await open(event, in: room, trace: trace, edits: .keep)
    }

    /// One opening of `event`, shared with every concurrent opening of the same event that treats edits the same way.
    private func open(_ event: EventId, in room: RoomId, trace: TraceID, edits: EditResolution) async -> FocusResult {
        let key = FocusKey(room: room, event: event, edits: edits)
        guard case .leading = flights.lead(key) else {
            return await TrackedContinuation.wait { flights.wait(for: key, $0) }
        }
        let result = await load(event, in: room, trace: trace, edits: edits)
        flights.finish(key, with: result)
        return result
    }

    /// The event `/timestamp_to_event` names nearest to `instant` in `direction`; the pagination controller focuses it
    /// and centres the nearest message (DC 9.9 "Jump to date"). `M_NOT_FOUND` means no event lies on that side of the
    /// instant, which is an answer, not a failure.
    package func event(at instant: ServerInstant, direction: PaginationDirection, in room: RoomId, trace: TraceID) async -> TimestampLookup {
        let request = GetEventByTimestamp(roomId: room, ts: instant.milliseconds, dir: direction == .backward ? .b : .f)
        do {
            let found = try await sender.read(request, scope: scope, options: ReadOptions(base: SendOptions(priority: .userInitiated, trace: trace)))
            return .event(found.value.eventId)
        } catch {
            return TimestampLookup(failure: error)
        }
    }

    /// Serves a placed event, or fetches and merges its context; an edit's original is focused instead while `edits`
    /// says to resolve (once: the original of an edit is not followed further).
    private func load(_ event: EventId, in room: RoomId, trace: TraceID, edits: EditResolution) async -> FocusResult {
        let stored: StoredFocus
        do {
            stored = try await readers.read({ snapshot throws(StoreFailure) in try Self.stored(event, in: room, edits: edits, snapshot) }).value
        } catch {
            return .storeFailed(error)
        }
        switch stored {
        case .placed(let placement):
            return .placed(placement)
        case .edit(let original):
            return await load(original, in: room, trace: trace, edits: .keep)
        case .notPlaced:
            break
        }
        let received: Received<GetEventContextResponse>
        do {
            received = try await sender.read(
                GetEventContext(roomId: room, eventId: event, limit: limit, filter: "{\"lazy_load_members\":true}"), scope: scope,
                options: ReadOptions(base: SendOptions(priority: .userInitiated, trace: trace)))
        } catch {
            return FocusResult(failure: error)
        }
        let merged: StoredFocus
        do {
            guard case .placed = try await merge(received, focus: event, in: room, trace: trace) else {
                return .notFound
            }
            merged = try await readers.read({ snapshot throws(StoreFailure) in try Self.stored(event, in: room, edits: edits, snapshot) }).value
        } catch {
            return .storeFailed(error)
        }
        switch merged {
        case .placed(let placement): return .placed(placement)
        case .edit(let original): return await load(original, in: room, trace: trace, edits: .keep)
        case .notPlaced: return .notFound
        }
    }

    /// Merges a context response as an island in one `.pagination(trace, .focus)` commit and reads where the focused
    /// event landed in that transaction. Whether it is an edit is read after the commit, once the relations index ran.
    private func merge(_ received: Received<GetEventContextResponse>, focus: EventId, in room: RoomId, trace: TraceID) async throws(StoreFailure)
        -> StoredFocus
    {
        let response = received.value
        let ordered = (response.eventsBefore ?? []).reversed() + (response.event.map { [$0] } ?? []) + (response.eventsAfter ?? [])
        let sorted = ReceivedRoomEvents(ordered, room: room, wireOrder: .oldestFirst, arrival: .context)
        guard sorted.ids.contains(focus) else {
            return .notPlaced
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
            guard case .applied = outcome else {
                return .notPlaced
            }
            return try Self.stored(focus, in: room, edits: .keep, txn)
        }.value
    }

    /// What the store holds of `event` in `room`: the original it edits when `edits` resolves and the event is an
    /// `m.replace` of an event of the room, else its placement, else nothing placed.
    private static func stored<T: RoomStateQuerying & ~Copyable>(_ event: EventId, in room: RoomId, edits: EditResolution, _ store: borrowing T)
        throws(StoreFailure) -> StoredFocus
    {
        if case .resolve = edits, let original = try original(of: event, in: room, store) {
            return .edit(of: original)
        }
        return try placement(of: event, in: room, store).map(StoredFocus.placed) ?? .notPlaced
    }

    /// The event `event` edits, when the relations index holds its cleartext `m.replace` relation to an event of `room`.
    private static func original<T: RoomStateQuerying & ~Copyable>(of event: EventId, in room: RoomId, _ store: borrowing T)
        throws(StoreFailure) -> EventId?
    {
        guard case .interned(let roomNid) = try store.lookup(room), case .interned(let reference) = try lookupEvent(event, in: store),
            reference.container == roomNid, let relation = try store.query(StoredRelationQuery.byRelating, reference.nid).first,
            case .replace = relation.kind, let target = relation.targetNid, let text = try store.query(FocusEventIDQuery.byNid, target).first,
            let original = try? EventId(text), case .interned(let targetReference) = try lookupEvent(original, in: store),
            targetReference.container == roomNid
        else {
            return nil
        }
        return original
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
    /// The event to centre on: the event asked for, or the original when it asked for an edit.
    package let event: EventId
    /// The sequence holding it.
    package let sequence: SequenceID
    /// Main, or an island not yet joined to main.
    package let role: SequenceRole

    /// The placement of `event` in `sequence` of `role`.
    package init(event: EventId, sequence: SequenceID, role: SequenceRole) {
        self.event = event
        self.sequence = sequence
        self.role = role
    }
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

/// What `/timestamp_to_event` answered (DC 9.9 "Jump to date").
package enum TimestampLookup: Sendable, Equatable {
    /// The event nearest to the instant in the asked direction.
    case event(EventId)
    /// `M_NOT_FOUND`: no event lies on that side of the instant.
    case noEventInDirection
    /// The server refused the room (history visibility).
    case forbidden
    /// The request failed.
    case unavailable(FailureClass)

    /// The answer of a failed request: a 404 is the spec's "no event in that direction".
    init(failure: NetworkFailure) {
        switch failure {
        case .rejected(.notFound, _): self = .noEventInDirection
        case .rejected(.forbidden, _): self = .forbidden
        case .rejected, .connectivity, .outcomeUnknown, .rateLimited, .serverUnavailable, .authentication, .interactiveAuthRequired,
            .protocolViolation, .cancelled, .localFault:
            self = .unavailable(failure.failureClass ?? .outcomeUnknown)
        }
    }
}

/// Whether a load follows an edit to its original: once, so a chain of edits never loops.
private enum EditResolution: Hashable, Sendable {
    /// An edit focuses its original.
    case resolve
    /// The event is focused as it is (it is already an edit's original).
    case keep
}

/// What the store holds of a focused event.
private enum StoredFocus: Sendable {
    /// It is placed here.
    case placed(FocusPlacement)
    /// It edits this event of the room, which is focused instead.
    case edit(of: EventId)
    /// It is not placed in any sequence of the room.
    case notPlaced
}

/// The ID of an interned event, by its integer.
private enum FocusEventIDQuery: StoreQuery {
    /// By integer.
    case byNid

    /// The event.
    typealias Bindings = EventNid
    /// The ID text.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT event_id FROM event_ref WHERE event_nid = ?1" }
    /// `datacore`.
    var module: SchemaModuleID { .dataCore }
}

/// One opening: a room, an event, and whether an edit resolves to its original (a link's opening and a jump's place
/// different events for the same edit, so they never share an answer).
private struct FocusKey: Hashable, Sendable {
    /// The room.
    let room: RoomId
    /// The event.
    let event: EventId
    /// Whether an edit resolves.
    let edits: EditResolution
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

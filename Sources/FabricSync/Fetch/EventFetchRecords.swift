internal import FabricAPI
package import FabricCore
internal import FabricProtocol
package import FabricStore

/// What the store knows about one ID before a fetch (DC 8.8): the event itself, a remembered outcome in
/// `event_fetch`, or nothing. The loader reads it before it requests, and the views that render a referenced event
/// (a reply's quote, a thread's root, DC 8.5 and 8.6) read it in their own snapshot, so a placeholder says whether the
/// event is being fetched, was not found or is forbidden without a second hop.
package enum KnownFetch: Sendable, Equatable {
    /// The event is stored in this room.
    case stored(LoadedEvent)
    /// A remembered outcome.
    case remembered(RememberedFetch)
    /// Nothing: the ID was never fetched.
    case unknown

    /// The store's knowledge of `event` in `room`, read in one snapshot.
    package static func read(_ event: EventId, in room: RoomId, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> KnownFetch {
        guard case .interned(let roomNid) = try snapshot.lookup(room) else {
            return .unknown
        }
        if case .interned(let reference) = try snapshot.lookup(event), reference.container == roomNid,
            let loaded = try LoadedEvent.read(event, reference: reference, in: snapshot)
        {
            return .stored(loaded)
        }
        switch try snapshot.query(EventFetchQuery.byKey, Parameters(roomNid, event.rawValue)).first {
        case .none, .some(.stored): return .unknown
        case .some(.notFound): return .remembered(.notFound)
        case .some(.forbidden): return .remembered(.forbidden)
        case .some(.failing): return .remembered(.failing)
        }
    }
}

/// An outcome `event_fetch` remembers.
package enum RememberedFetch: Sendable, Equatable {
    /// 404, for good.
    case notFound
    /// 403, for good.
    case forbidden
    /// Failing; requested again once its retry instant passed (in this process, at once after a restart).
    case failing
}

/// What one fetch answered, before it is committed.
enum FetchedOutcome: Sendable {
    /// The event.
    case found(ReceivedEvent)
    /// The server does not have it in this room.
    case notFound
    /// The server refused access.
    case forbidden
    /// The request failed with this class.
    case failing(FailureClass)

    /// The outcome of a request's result: 404 is not found, 403 forbidden, any other definitive rejection is
    /// not found too (the server will never return it), an event of another room or ID is not this one.
    init(_ answer: Result<Received<ReceivedEvent>, NetworkFailure>) {
        switch answer {
        case .success(let received):
            self = .found(received.value)
        case .failure(.rejected(.forbidden, _)), .failure(.rejected(_, status: 403)):
            self = .forbidden
        case .failure(.rejected):
            self = .notFound
        case .failure(let failure):
            self = .failing(failure.failureClass ?? .outcomeUnknown)
        }
    }

    /// Writes the outcome: the event stored unplaced and `event_fetch` updated, in one transaction.
    func commit(_ key: LoadKey, settlement: FetchedEventSettlement, in txn: inout WriteTransaction) throws(StoreFailure) -> CommittedFetch {
        let roomNid = try txn.intern(key.room)
        let bindings: (FetchOutcome, Int64) -> Parameters<RoomNid, String, FetchOutcome, Int64> = { outcome, attempts in
            Parameters(roomNid, key.event.rawValue, outcome, attempts)
        }
        let effect = StatementEffect.changes([.timeline: [.event(key.room, key.event)]])
        switch self {
        case .found(let event):
            let sorted = ReceivedRoomEvents([event], room: key.room, wireOrder: .oldestFirst, arrival: .fetchedById)
            guard sorted.ids == [key.event] else {
                try txn.execute(EventFetchUpsert.row, bindings(.notFound, 0), effect: effect)
                return .load(.notFound)
            }
            try settlement.storeUnplaced(sorted, members: [], in: &txn)
            guard case .interned(let reference) = try txn.lookup(key.event), reference.container == roomNid,
                let loaded = try LoadedEvent.read(key.event, reference: reference, in: txn)
            else {
                try txn.execute(EventFetchUpsert.row, bindings(.notFound, 0), effect: effect)
                return .load(.notFound)
            }
            try txn.execute(EventFetchUpsert.row, bindings(.stored, 0), effect: effect)
            return .load(.stored(loaded))
        case .notFound:
            try txn.execute(EventFetchUpsert.row, bindings(.notFound, 0), effect: effect)
            return .load(.notFound)
        case .forbidden:
            try txn.execute(EventFetchUpsert.row, bindings(.forbidden, 0), effect: effect)
            return .load(.forbidden)
        case .failing(let failure):
            let previous = try txn.query(EventFetchAttemptsQuery.byKey, Parameters(roomNid, key.event.rawValue)).first ?? 0
            let attempts = min(previous, Int64(Int32.max)) + 1
            try txn.execute(EventFetchUpsert.row, bindings(.failing, attempts), effect: effect)
            let attempt = (try? RetryAttempt(Int(attempts))) ?? .first
            return .unavailable(failure, attempt)
        }
    }
}

/// What a committed fetch returns to the loader.
enum CommittedFetch: Sendable, Equatable {
    /// A final answer.
    case load(EventLoad)
    /// Still failing after this counted attempt.
    case unavailable(FailureClass, RetryAttempt)

    /// The answer a caller sees.
    var load: EventLoad {
        switch self {
        case .load(let load): load
        case .unavailable(let failure, _): .unavailable(failure)
        }
    }
}

/// The loaded form of a stored event.
extension LoadedEvent {
    /// The stored event `reference` of `event`, with where it is placed; `nil` when it has no `event` row.
    static func read<T: RoomStateQuerying & ~Copyable>(_ event: EventId, reference: EventReference, in store: borrowing T)
        throws(StoreFailure) -> LoadedEvent?
    {
        guard try store.query(EventRowQuery.byNid, reference.nid).first != nil else {
            return nil
        }
        let placement: LoadedPlacement =
            switch try store.query(ItemPositionQuery.ofEvent, reference.nid.value).first {
            case .some(let position): .placed(position.role)
            case .none: .unplaced
            }
        return LoadedEvent(event: event, nid: reference.nid, placement: placement)
    }
}

/// Request slots of the loader: at most `perRoom` per room and `perAccount` in all (DC 8.8 "2 per room, 6 per
/// account"); a released slot goes to the oldest waiter whose room has room for it.
struct FetchSlots {
    /// The most requests per room.
    let perRoom: Int
    /// The most requests in all.
    let perAccount: Int
    /// Requests running per room.
    private var running: [RoomId: Int] = [:]
    /// Waiters, oldest first.
    private var waiting: [SlotWaiter] = []

    /// Slots with these limits.
    init(perRoom: Int, perAccount: Int) {
        self.perRoom = perRoom
        self.perAccount = perAccount
    }

    /// Takes a slot for `room` when one is free, or says that the caller must queue for one.
    mutating func acquire(_ room: RoomId) -> SlotGrant {
        guard admits(room) else {
            return .mustWait
        }
        running[room, default: 0] += 1
        return .acquired
    }

    /// Queues a caller that found no free slot; it resumes holding one.
    mutating func wait(for room: RoomId, _ resumer: TrackedResumer<Void, Never>) {
        waiting.append(SlotWaiter(room: room, resumer: resumer))
    }

    /// Frees a slot of `room` and hands free slots to waiters.
    mutating func release(_ room: RoomId) {
        running[room] = max((running[room] ?? 1) - 1, 0)
        while let index = waiting.firstIndex(where: { admits($0.room) }) {
            let waiter = waiting.remove(at: index)
            running[waiter.room, default: 0] += 1
            waiter.resumer.resume(returning: ())
        }
    }

    /// Whether a request for `room` fits.
    private func admits(_ room: RoomId) -> Bool {
        running[room, default: 0] < perRoom && running.values.reduce(0, +) < perAccount
    }
}

/// What `FetchSlots.acquire(_:)` gave the caller.
enum SlotGrant: Sendable, Equatable {
    /// The caller holds a slot and releases it after its request.
    case acquired
    /// No slot was free: the caller queues through `FetchSlots.wait(for:_:)` inside `TrackedContinuation.wait` and resumes holding one.
    case mustWait
}

/// One caller waiting for a slot.
private struct SlotWaiter {
    /// The room it fetches in.
    let room: RoomId
    /// Resumes it (a tracked wait, backbone 3.7).
    let resumer: TrackedResumer<Void, Never>
}

/// Whether an event row exists.
private enum EventRowQuery: StoreQuery {
    /// By integer.
    case byNid

    /// The event.
    typealias Bindings = EventNid
    /// The integer, when stored.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT event_nid FROM event WHERE event_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Once per load.
    var heat: StatementHeat { .hot }
}

/// Reads an ID's remembered outcome.
private enum EventFetchQuery: StoreQuery {
    /// By room and event ID.
    case byKey

    /// Room, event ID.
    typealias Bindings = Parameters<RoomNid, String>
    /// The outcome.
    typealias Row = FetchOutcome

    /// The SQL.
    var sql: StaticString { "SELECT outcome FROM event_fetch WHERE room_nid = ?1 AND event_id = ?2" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Once per load.
    var heat: StatementHeat { .hot }
}

/// Reads an ID's counted attempts.
private enum EventFetchAttemptsQuery: StoreQuery {
    /// By room and event ID.
    case byKey

    /// Room, event ID.
    typealias Bindings = Parameters<RoomNid, String>
    /// The attempts.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT attempts FROM event_fetch WHERE room_nid = ?1 AND event_id = ?2" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Writes an ID's outcome.
private enum EventFetchUpsert: StoreStatement {
    /// The upsert.
    case row

    /// Room, event ID, outcome, attempts.
    typealias Bindings = Parameters<RoomNid, String, FetchOutcome, Int64>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO event_fetch (room_nid, event_id, outcome, attempts, recorded_commit)
        VALUES (?1, ?2, ?3, ?4, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        ON CONFLICT (room_nid, event_id) DO UPDATE SET outcome = excluded.outcome, attempts = excluded.attempts,
          recorded_commit = excluded.recorded_commit
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Outcomes decode from their code.
extension FetchOutcome: SQLRowDecodable {
    /// Decodes `outcome`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        self = try row.code(FetchOutcome.self, 0)
    }
}

package import FabricAPI
package import FabricCore
package import FabricStore
package import FabricWork

/// The store-backed, single-flight loader of events that are referenced but not stored: reply targets,
/// relation targets, thread roots (DC 8.8, relations mode 8). Owner only.
///
/// A load reads the store first: a stored event (placed or not) is returned at once, and a remembered outcome in
/// `event_fetch` answers without a request: `notFound` and `forbidden` for good (the negative cache), `failing`
/// until its retry instant. Only an ID with no row, or a failing row whose retry instant passed, is requested
/// with `GET /rooms/{roomId}/event/{eventId}`; concurrent loads of one ID share that request, and at most 2
/// requests per room and 6 per account run at once. A found event is stored unplaced (`Arrival.fetchedById`),
/// and every outcome is written to `event_fetch` in the same commit, so a cold start with many missing reply
/// targets fetches each of them once (Law 13). Nothing on the first-frame path awaits the loader.
///
/// ```swift
/// switch await loader.load(target, in: room, trace: .random()) {
/// case .stored(let loaded): render(loaded)
/// case .notFound, .forbidden, .unavailable, .storeFailed: renderPlaceholder()
/// }
/// ```
package actor EventLoader {
    /// The coordinator.
    private let sender: any RequestSender
    /// The account the requests are sent for.
    private let scope: RequestScope
    /// The store's readers.
    private let readers: ReaderPool
    /// The writer of fetched events and outcomes.
    let writer: FencedWriter
    /// The follow-up writes of a stored event.
    private let settlement: FetchedEventSettlement
    /// The process's clocks: retry instants and every commit's `now` are their continuous reading (backbone 3.7).
    let time: TimeSource
    /// The creator of the resolution of mentioned people the store knows nothing of (`resolveMentioned`); nil where
    /// the composition runs no such work.
    let lookups: IntentCreator?
    /// Loads in flight, by room and event.
    private var flights = SingleFlight<LoadKey, EventLoad>()
    /// The request slots.
    private var slots = FetchSlots(perRoom: 2, perAccount: 6)
    /// When each failing ID may be requested again, in this process, and its last failure.
    private var retryAt: [LoadKey: PendingRetry] = [:]

    /// A loader for `account`'s store, timing retries and commits on `time`'s continuous clock.
    package init(
        sender: any RequestSender, account: AccountKey, readers: ReaderPool, writer: FencedWriter, settlement: FetchedEventSettlement, time: TimeSource,
        lookups: IntentCreator? = nil
    ) {
        self.lookups = lookups
        self.sender = sender
        scope = .account(account)
        self.readers = readers
        self.writer = writer
        self.settlement = settlement
        self.time = time
    }

    /// The current instant on the process's continuous clock.
    private func now() -> ContinuousClock.Instant {
        time.continuousNow
    }

    /// The stored event, or the outcome of fetching it once.
    package func load(_ event: EventId, in room: RoomId, trace: TraceID, waitsForRetry: Bool = false) async -> EventLoad {
        let key = LoadKey(room: room, event: event)
        guard case .leading = flights.lead(key) else {
            return await TrackedContinuation.wait { flights.wait(for: key, $0) }
        }
        let result = await resolve(key, trace: trace, waitsForRetry: waitsForRetry)
        flights.finish(key, with: result)
        return result
    }

    /// How many loads of `event` wait for the request in flight (diagnostics and tests).
    package func waitingLoads(of event: EventId, in room: RoomId) -> Int {
        flights.waiters(of: LoadKey(room: room, event: event))
    }

    /// The store's answer, or a request when the store has none.
    private func resolve(_ key: LoadKey, trace: TraceID, waitsForRetry: Bool) async -> EventLoad {
        let known: KnownFetch
        do {
            known = try await readers.read { snapshot throws(StoreFailure) in try KnownFetch.read(key.event, in: key.room, snapshot) }.value
        } catch {
            return .storeFailed(error)
        }
        switch known {
        case .stored(let loaded):
            return .stored(loaded)
        case .remembered(.notFound):
            return .notFound
        case .remembered(.forbidden):
            return .forbidden
        case .remembered(.failing):
            if let pending = retryAt[key], now() < pending.at {
                guard waitsForRetry else { return .unavailable(pending.failure) }
                let clock = OpenedClock.continuous(of: time)
                guard (try? await clock.sleep(for: now().duration(to: pending.at))) != nil else {
                    return .unavailable(pending.failure)
                }
                return await resolve(key, trace: trace, waitsForRetry: false)
            }
            return await fetch(key, trace: trace)
        case .unknown:
            return await fetch(key, trace: trace)
        }
    }

    /// Requests the event within the slot limits and commits what came back.
    private func fetch(_ key: LoadKey, trace: TraceID) async -> EventLoad {
        switch slots.acquire(key.room) {
        case .acquired: break
        case .mustWait: await TrackedContinuation.wait { slots.wait(for: key.room, $0) }
        }
        let answer: Result<Received<ReceivedEvent>, NetworkFailure>
        do {
            answer = .success(
                try await sender.read(
                    GetOneRoomEvent(roomId: key.room, eventId: key.event), scope: scope,
                    options: ReadOptions(base: SendOptions(priority: .visible, trace: trace))))
        } catch {
            answer = .failure(error)
        }
        slots.release(key.room)
        let outcome = FetchedOutcome(answer)
        do {
            let settlement = self.settlement
            let receivedAt: ContinuousClock.Instant =
                switch answer {
                case .success(let received): received.receivedAt
                case .failure: now()
                }
            let context = CommitContext(attention: .none, now: now(), receivedAt: receivedAt)
            let result = try await writer.write(.pagination(trace, .focus), context: context) { txn throws(StoreFailure) in
                try outcome.commit(key, settlement: settlement, in: &txn)
            }.value
            if case .unavailable(let failure, let attempts) = result {
                retryAt[key] = PendingRetry(at: now() + RetryPolicy.backoff(profile: .bestEffort, attempt: attempts, jitter: .none), failure: failure)
                return .unavailable(failure)
            }
            retryAt[key] = nil
            return result.load
        } catch {
            return .storeFailed(error)
        }
    }
}

/// What a load found.
package enum EventLoad: Sendable, Equatable {
    /// Stored, now or already.
    case stored(LoadedEvent)
    /// The server answered 404.
    case notFound
    /// The server answered 403.
    case forbidden
    /// Still failing; retried under the `bestEffort` profile.
    case unavailable(FailureClass)
    /// The store could not be read or written.
    case storeFailed(StoreFailure)
}

/// A stored event as a load returns it.
package struct LoadedEvent: Sendable, Equatable {
    /// The event.
    package let event: EventId
    /// Its integer.
    package let nid: EventNid
    /// Whether a sequence of the room places it.
    package let placement: LoadedPlacement
}

/// Whether a loaded event is placed in the room's order.
package enum LoadedPlacement: Sendable, Equatable {
    /// Known but unplaced: it never renders inside a timeline (DC 3.3).
    case unplaced
    /// Placed in a sequence of this role.
    case placed(SequenceRole)
}

/// When a failing ID may be requested again.
private struct PendingRetry: Sendable {
    /// The retry instant.
    let at: ContinuousClock.Instant
    /// The last failure, reported until then.
    let failure: FailureClass
}

/// One loaded ID: a room and an event.
struct LoadKey: Hashable, Sendable {
    /// The room.
    let room: RoomId
    /// The event.
    let event: EventId
}

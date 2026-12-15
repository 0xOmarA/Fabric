import FabricAPI
import FabricCore
import Foundation

/// Steps 5 and 6 of admission and the transport (ES 1.3.1): join an identical read in flight or take a
/// slot, pass the task's `RequestStartGate`, start the exchange, and wait for it under its deadlines.
extension RequestCoordinator {
    /// Runs one exchange of `request` with `authorization` as attempt `attempt`, returning what happened on
    /// the wire, how long it took and whether this caller records it. `breaker` is how the request passed
    /// admission; an exchange the request starts keeps it for the record of its outcome.
    func exchange(
        _ request: PreparedRequest, on origin: RequestOrigin, authorization: GrantedAuthorization, attempt: Int,
        breaker: BreakerClearance
    ) async throws(NetworkFailure) -> WireResult {
        let url: URL
        do {
            url = try request.url(on: origin)
        } catch {
            throw .localFault(.unbuildableRequest(error))
        }
        let trace = RequestTrace(id: request.options.trace, attempt: attempt)
        let key: SingleFlightKey? =
            switch request.sharing {
            case .singleFlight(let key): key.sent(with: authorization.used)
            case .exclusive: nil
            }
        if let key, let joined = inFlight.join(key) {
            return await wait(on: joined, role: .joined)
        }
        let grant: SlotGrant
        do {
            grant = try await slots.acquire(
                SlotKey(scope: request.scope, rateClass: request.rateClass),
                priority: request.options.priority, opening: request.transfer?.opening)
        } catch {
            throw .cancelled
        }
        guard !Task.isCancelled else {
            slots.release(grant)
            throw .cancelled
        }
        if let key, let joined = inFlight.join(key) {
            slots.release(grant)
            return await wait(on: joined, role: .joined)
        }
        // The last moment before a byte of the request may be written: a request held at admission or for its slot
        // never passed it. A gate that refuses (the step that owns the request was cancelled) stops it here.
        if let gate = RequestStartGate.current, await !gate() {
            slots.release(grant)
            throw .cancelled
        }
        let exchange = start(request, sharedAs: key, url: url, authorization: authorization, trace: trace, grant: grant, breaker: breaker)
        return await wait(on: ExchangeAttachment(exchange: exchange, ticket: exchange.attach()), role: .leader)
    }

    /// Creates, registers (shareable under `key` when given) and starts the exchange of `request`.
    private func start(
        _ request: PreparedRequest, sharedAs key: SingleFlightKey?, url: URL, authorization: GrantedAuthorization, trace: RequestTrace,
        grant: SlotGrant, breaker: BreakerClearance
    ) -> Exchange {
        let facts = ExchangeFacts(
            scope: request.scope, operation: request.operation, rateClass: request.rateClass, effect: request.effect,
            profile: request.profile, epoch: epoch, trace: trace, transfer: request.transfer, breaker: breaker, bound: request.bound)
        let table = inFlight
        let slots = slots
        let signpost = Signposts.begin(request.transfer == nil ? .netRequest : .netTransfer)
        let exchange = Exchange(id: inFlight.nextID(), facts: facts, clock: clock, board: progress) { finished in
            signpost.end()
            Self.settle(finished, returning: grant, to: slots) { table.remove($0) }
        }
        inFlight.insert(exchange, sharedAs: key)
        let transportRequest = TransportRequest(
            method: request.method, url: url, headers: headers(of: request), authorization: authorization.header,
            body: request.body, session: request.session, backstop: backstop(for: request.profile),
            destination: destination(of: request))
        let handle = configuration.transport.start(transportRequest, observer: exchange)
        exchange.begin(handle)
        return exchange
    }

    /// Hands back what the completed exchange `finished` held: first `grant` to `slots`, then its entry, through
    /// `leave` (the in-flight table's removal). A task waiting for the slot counts busy from the release, before the
    /// in-flight count falls, so a manual host's `settle {untilExchanges}` never answers between the two with that task
    /// still parked (backbone 3.7, ES 1.3.1). It matters most when no caller is attached any more (every caller left
    /// while the transport still ran): nothing else of the exchange is then busy when its count falls.
    static func settle(_ finished: Exchange, returning grant: SlotGrant, to slots: RateClassGate, leaving leave: (Exchange) -> Void) {
        slots.release(grant)
        leave(finished)
    }

    /// Waits for the attached exchange under its deadline watch.
    private func wait(on attachment: ExchangeAttachment, role: ExchangeRole) async -> WireResult {
        let exchange = attachment.exchange
        let received = await outcome(of: attachment)
        let activity = exchange.activity
        return WireResult(
            outcome: received.outcome, role: role, duty: received.duty, breaker: exchange.facts.breaker,
            duration: activity.startedAt.duration(to: clock.now), receivedBytes: activity.receivedBytes,
            trace: exchange.facts.trace)
    }

    /// Waits for the outcome of the attached exchange while its deadline watch runs beside it as a tracked child
    /// task (backbone 3.7); the outcome cancels the watch, and the scope ends once the watch has.
    private func outcome(of attachment: ExchangeAttachment) async -> CallerOutcome {
        let exchange = attachment.exchange
        let watches = deadlineWatches
        return await withTrackedTaskGroup(in: configuration.time.activity, of: Void.self) { group in
            group.addTask("net.exchange.deadlines") {
                watches.opened()
                await exchange.watchDeadlines()
                watches.closed()
            }
            let outcome = await exchange.outcome(for: attachment.ticket)
            group.cancelAll()
            return outcome
        }
    }

    /// The request headers other than `Authorization`.
    private func headers(of request: PreparedRequest) -> [RequestHeader] {
        let contentType: [RequestHeader] =
            switch request.contentType {
            case .absent: []
            case .header(let value): [RequestHeader(name: "Content-Type", value: value)]
            }
        return contentType + request.extraHeaders
    }

    /// Where the answer's body goes.
    private func destination(of request: PreparedRequest) -> BodyDestination {
        switch (request.destination, configuration.spill, request.scope) {
        case (.file(let plan), _, _):
            return .file(plan)
        case (.spillSync, .accounts(let paths, let threshold), .account(let account)):
            return .spill(SpillPlan(threshold: threshold.bytes, folder: paths.account(account).spillFolder, name: .sync))
        case (.spillSync, _, _), (.memory, _, _):
            return .memory
        }
    }

    /// The `timeoutInterval` backstop: well behind the coordinator's own first-byte and idle deadlines, so it
    /// fires only if the coordinator's watch could not; none under a manual clock (`CoordinatorBackstops`).
    private func backstop(for profile: TimeoutProfile) -> TransportBackstop {
        switch configuration.backstops {
        case .systemTimeouts: .after(Self.backstopDuration(for: profile))
        case .disabled: .none
        }
    }

    /// The real-time backstop of `profile`: 60 s behind the later of its first-byte and idle deadlines.
    static func backstopDuration(for profile: TimeoutProfile) -> Duration {
        max(profile.firstByteDeadline, profile.idleDeadline) + .seconds(60)
    }
}

/// What one exchange produced for one caller.
struct WireResult: Sendable {
    /// The outcome.
    let outcome: TransportOutcome
    /// Whether this caller started the exchange or joined it.
    let role: ExchangeRole
    /// Whether this caller records the exchange's effects; one caller per exchange does.
    let duty: OutcomeDuty
    /// How the request that started the exchange passed its breaker.
    let breaker: BreakerClearance
    /// From the exchange's start to its end.
    let duration: Duration
    /// Response body bytes.
    let receivedBytes: Int
    /// The exchange's trace.
    let trace: RequestTrace
}

/// A caller's part in an exchange.
enum ExchangeRole: Sendable, Equatable {
    /// It started the exchange.
    case leader
    /// It joined an identical read in flight.
    case joined
}

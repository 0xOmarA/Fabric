import FabricAPI
import FabricCore
import Foundation

/// Steps 5 and 6 of admission and the transport (ES 1.3.1): join an identical read in flight or take a
/// slot, start the exchange, and wait for it under its deadlines.
extension RequestCoordinator {
    /// Runs one exchange of `request` with `authorization` as attempt `attempt`, returning what happened on
    /// the wire and how long it took.
    func exchange(
        _ request: PreparedRequest, on homeserver: HomeserverURL, authorization: GrantedAuthorization, attempt: Int
    ) async throws(NetworkFailure) -> WireResult {
        let url: URL
        do {
            url = try request.url(on: homeserver)
        } catch {
            throw .localFault(.unbuildableRequest(error))
        }
        let trace = RequestTrace(id: request.options.trace, attempt: attempt)
        if case .singleFlight(let key) = request.sharing, let shared = inFlight.shared(key) {
            return await wait(on: shared, joined: .joined)
        }
        let grant: SlotGrant
        do {
            grant = try await slots.acquire(SlotKey(scope: request.scope, rateClass: request.rateClass), priority: request.options.priority)
        } catch {
            throw .cancelled
        }
        guard !Task.isCancelled else {
            slots.release(grant)
            throw .cancelled
        }
        if case .singleFlight(let key) = request.sharing, let shared = inFlight.shared(key) {
            slots.release(grant)
            return await wait(on: shared, joined: .joined)
        }
        let exchange = start(request, url: url, authorization: authorization, trace: trace, grant: grant)
        return await wait(on: exchange, joined: .leader)
    }

    /// Creates, registers and starts the exchange of `request`.
    private func start(
        _ request: PreparedRequest, url: URL, authorization: GrantedAuthorization, trace: RequestTrace, grant: SlotGrant
    ) -> Exchange {
        let facts = ExchangeFacts(
            scope: request.scope, operation: request.operation, rateClass: request.rateClass, effect: request.effect,
            profile: request.profile, epoch: epoch, trace: trace, transfer: request.transfer)
        let table = inFlight
        let slots = slots
        let exchange = Exchange(id: inFlight.nextID(), facts: facts, clock: clock, board: progress) { finished in
            table.remove(finished)
            slots.release(grant)
        }
        let key: SingleFlightKey? =
            switch request.sharing {
            case .singleFlight(let key): key
            case .exclusive: nil
            }
        inFlight.insert(exchange, sharedAs: key)
        let transportRequest = TransportRequest(
            method: request.method, url: url, headers: headers(of: request), authorization: authorization.header,
            body: request.body, session: request.session, backstop: Self.backstop(for: request.profile),
            destination: destination(of: request))
        let handle = configuration.transport.start(transportRequest, observer: exchange)
        exchange.begin(handle)
        return exchange
    }

    /// Waits for `exchange` under its deadline watch.
    private func wait(on exchange: Exchange, joined: ExchangeRole) async -> WireResult {
        let ticket = exchange.attach()
        let outcome = await withTaskGroup(of: WatchEvent.self) { group -> TransportOutcome in
            group.addTask { .outcome(await exchange.outcome(for: ticket)) }
            group.addTask {
                await exchange.watchDeadlines()
                return .watchEnded
            }
            while let event = await group.next() {
                if case .outcome(let outcome) = event {
                    group.cancelAll()
                    return outcome
                }
            }
            return .cancelledByFabric(.caller)
        }
        let activity = exchange.activity
        return WireResult(
            outcome: outcome, role: joined, duration: activity.startedAt.duration(to: clock.now),
            receivedBytes: activity.receivedBytes, trace: exchange.facts.trace)
    }

    /// The request headers other than `Authorization`.
    private func headers(of request: PreparedRequest) -> [RequestHeader] {
        switch request.contentType {
        case .absent: []
        case .header(let value): [RequestHeader(name: "Content-Type", value: value)]
        }
    }

    /// Where the answer's body goes.
    private func destination(of request: PreparedRequest) -> BodyDestination {
        switch (request.destination, configuration.spill, request.scope) {
        case (.file(let url), _, _):
            return .file(url)
        case (.spillSync, .accounts(let paths), .account(let account)):
            let files = paths.account(account)
            return .spill(SpillPlan(threshold: SpillLocation.threshold, partial: files.partialSpillFile(.sync), complete: files.spillFile(.sync)))
        case (.spillSync, _, _), (.memory, _, _):
            return .memory
        }
    }

    /// The `timeoutInterval` backstop: well behind the coordinator's own first-byte and idle deadlines, so it
    /// fires only if the coordinator's watch could not.
    private static func backstop(for profile: TimeoutProfile) -> Duration {
        max(profile.firstByteDeadline, profile.idleDeadline) + .seconds(60)
    }
}

/// What one exchange produced for one caller.
struct WireResult: Sendable {
    /// The outcome.
    let outcome: TransportOutcome
    /// Whether this caller started the exchange or joined it.
    let role: ExchangeRole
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

/// What the wait's child tasks report.
private enum WatchEvent: Sendable {
    /// The exchange ended.
    case outcome(TransportOutcome)
    /// The deadline watch ended.
    case watchEnded
}

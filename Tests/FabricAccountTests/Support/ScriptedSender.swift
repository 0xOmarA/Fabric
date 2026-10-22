import FabricAPI
import FabricCore
import Synchronization

/// A `RequestSender` that answers each operation from a script and records every request, for the sign-in and
/// refresh unit tests. (FabricAccountTests links FabricAccount only, so it carries its own scripted sender
/// instead of FabricTestDoubles' `FakeRequestSender`.)
///
/// Answers are typed values or classified failures, exactly what the coordinator returns; an answer can be
/// held until the test releases it, so a test can line up concurrent callers behind one request.
final class ScriptedSender: RequestSender {
    /// The scripts and the log.
    private let state = Mutex(SenderScript())

    /// An empty script.
    init() {}

    /// Appends `answer` to the script of `operation`; `times` answers that many requests with it.
    func script(_ operation: OperationID, _ answer: ScriptedAnswer, times: Int = 1) {
        state.withLock { $0.answers[operation, default: []] += Array(repeating: answer, count: times) }
    }

    /// Every request so far.
    var requests: [SentRequest] {
        state.withLock { $0.sent }
    }

    /// The requests of `operation` so far.
    func requests(_ operation: OperationID) -> [SentRequest] {
        requests.filter { $0.operation == operation }
    }

    /// Records the request and answers it from the script.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure)
        -> Received<E.Response>
    {
        let answer = state.withLock { state -> ScriptedAnswer? in
            state.sent.append(
                SentRequest(
                    operation: E.operation, location: endpoint.location, scope: scope, query: endpoint.query,
                    body: Self.bytes(of: endpoint.body)))
            guard var queue = state.answers[E.operation], !queue.isEmpty else {
                return nil
            }
            let next = queue.removeFirst()
            state.answers[E.operation] = queue
            return next
        }
        guard let answer else {
            throw .localFault(.unclassifiedTransportOutcome)
        }
        return try await Self.resolve(answer, as: E.Response.self, trace: options.trace)
    }

    /// The same as `send`.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure)
        -> Received<E.Response>
    {
        try await send(endpoint, scope: scope, options: options.base)
    }

    /// The value or failure an answer stands for, after its gate opened.
    private static func resolve<Response: Sendable>(
        _ answer: ScriptedAnswer, as type: Response.Type, trace: TraceID
    ) async throws(NetworkFailure) -> Received<Response> {
        switch answer {
        case .value(let value, let date):
            guard let typed = value as? Response else {
                throw .localFault(.unclassifiedTransportOutcome)
            }
            return Received(value: typed, receivedAt: .now, serverDate: date, trace: RequestTrace(id: trace, attempt: 1))
        case .failure(let failure):
            throw failure
        case .held(let gate, let inner):
            switch await gate.wait() {
            case .opened: return try await resolve(inner, as: type, trace: trace)
            case .cancelled: throw .cancelled
            }
        case .computed(let make):
            return try await resolve(make(), as: type, trace: trace)
        }
    }

    /// The bytes of a request body.
    private static func bytes(of body: RequestBody) -> [UInt8]? {
        switch body {
        case .none, .file: nil
        case .json(let json): json.bytes
        case .form(let form): form.bytes
        }
    }
}

/// One scripted answer.
enum ScriptedAnswer: Sendable {
    /// A 2xx answer with this decoded value and `Date` header.
    case value(any Sendable, date: Knowledge<ServerInstant>)
    /// A classified failure.
    case failure(NetworkFailure)
    /// `inner`, once `gate` opens.
    indirect case held(Gate, ScriptedAnswer)
    /// The answer `make` builds when the request arrives, from what the test learned by then.
    case computed(@Sendable () -> ScriptedAnswer)

    /// A value answer without a `Date` header.
    static func value(_ value: any Sendable) -> ScriptedAnswer {
        .value(value, date: .unknown(.notReportedByServer))
    }
}

/// A request as the sender saw it.
struct SentRequest: Sendable {
    /// The operation.
    let operation: OperationID
    /// Where it went: a homeserver path or an absolute address (a `submit_url`).
    let location: EndpointLocation
    /// Whose credentials it used.
    let scope: RequestScope
    /// The query parameters.
    let query: [QueryItem]
    /// The body bytes.
    let body: [UInt8]?

    /// The body as text.
    var text: String {
        body.map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}

/// A one-shot gate a held answer waits on, which also counts its waiters.
final class Gate: Sendable {
    /// Whether it opened, the parked waiters and how many arrived.
    private let state = Mutex(GateState())

    /// A closed gate.
    init() {}

    /// How many callers reached the gate.
    var arrivals: Int {
        state.withLock { $0.arrivals }
    }

    /// Opens the gate for every waiter, present and future.
    func open() {
        let waiters = state.withLock { state -> [CheckedContinuation<GateExit, Never>] in
            state.open = true
            defer { state.waiters = [:] }
            return Array(state.waiters.values)
        }
        waiters.forEach { $0.resume(returning: .opened) }
    }

    /// Returns once the gate is open, or when the waiting task is cancelled first (a cancelled request).
    func wait() async -> GateExit {
        let arrival = state.withLock { state -> GateArrival in
            state.arrivals += 1
            return GateArrival(ticket: state.arrivals, reached: state.arrivalWaiters.takeReached(state.arrivals))
        }
        arrival.reached.forEach { $0.resume() }
        let ticket = arrival.ticket
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<GateExit, Never>) in
                let exit = state.withLock { state -> GateExit? in
                    if state.cancelled.remove(ticket) != nil {
                        return .cancelled
                    }
                    guard state.open else {
                        state.waiters[ticket] = continuation
                        return nil
                    }
                    return .opened
                }
                exit.map { continuation.resume(returning: $0) }
            }
        } onCancel: {
            let waiter = state.withLock { state -> CheckedContinuation<GateExit, Never>? in
                guard let waiter = state.waiters.removeValue(forKey: ticket) else {
                    state.cancelled.insert(ticket)
                    return nil
                }
                return waiter
            }
            waiter?.resume(returning: .cancelled)
        }
    }

    /// Returns once `count` callers reached the gate (or the waiting task is cancelled). The caller parks until the
    /// arrival that makes `count` resumes it, however long a busy machine takes, so a test never reads the
    /// arrivals before the code under test got to the gate; code that never arrives runs the test into its time
    /// limit instead of passing on a stale count.
    func waitForArrivals(_ count: Int) async {
        let ticket = state.withLock { $0.arrivalWaiters.nextTicket() }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let now = state.withLock { state in
                    state.arrivalWaiters.park(continuation, ticket: ticket, target: count, current: state.arrivals)
                }
                now?.resume()
            }
        } onCancel: {
            state.withLock { $0.arrivalWaiters.cancel(ticket) }?.resume()
        }
    }
}

/// What one arrival at a gate took from its state.
private struct GateArrival {
    /// The arrival's number, which also tickets its wait.
    let ticket: Int
    /// The `waitForArrivals` callers this arrival satisfied, resumed after the lock is released.
    let reached: [CheckedContinuation<Void, Never>]
}

/// The state of a gate.
private struct GateState {
    /// Whether it opened.
    var open = false
    /// How many callers arrived.
    var arrivals = 0
    /// Callers waiting, by arrival number.
    var waiters: [Int: CheckedContinuation<GateExit, Never>] = [:]
    /// Arrivals cancelled before they parked.
    var cancelled: Set<Int> = []
    /// `waitForArrivals` callers parked until enough callers arrive.
    var arrivalWaiters = CountWaiters()
}

/// How a wait at a gate ended.
enum GateExit: Sendable {
    /// The gate opened.
    case opened
    /// The waiting task was cancelled.
    case cancelled
}

/// The scripts and the log of a sender.
private struct SenderScript {
    /// Answers per operation, oldest first.
    var answers: [OperationID: [ScriptedAnswer]] = [:]
    /// Requests in arrival order.
    var sent: [SentRequest] = []
}

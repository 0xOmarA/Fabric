import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Synchronization
import Testing

/// The yield rule of the engine's request (backbone 3.3, DC 6.3 step 5; BB-A33): a `requested` stop finishes a response
/// that has received a byte and cancels one that has not, deciding by what the byte source knows when the yield arrives.
@Suite(.scratchDirectory)
struct SyncEngineYieldTests {
    /// The response's head has arrived but no body count was published yet when the yield arrives: the engine asks the
    /// byte source, keeps the request, and applies the response before it stops. Before, it read only the published
    /// body counts, cancelled the request and lost a response whose server compute was paid.
    @Test func yieldAfterTheHeadFinishesTheResponse() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        let server = HeadFirstServer(body: SyntheticSync.response(nextBatch: "s1"), receivedAt: local.time.continuous.continuousInstant)
        let parts = SyncEngineParts(
            store: local.fixture.store, writer: local.writer, readers: local.readers, sender: server, bytes: server, crypto: local.crypto,
            verification: local.verification, kinds: local.kinds, user: LocalEngine.me, role: .agent, time: local.time.timeSource, observer: SilentSyncObserver(),
            jitter: .none)
        let stop = SyncStopSwitch()
        let engine = SyncEngine(parts: parts, stop: stop)
        let running = Task { try await engine.run() }
        await server.waitUntilHeadArrived()

        // Act
        stop.request(.requested)
        let decision = await server.waitForDecision()
        server.release()
        let ended = try await running.value
        let token = try await local.read { snapshot throws(StoreFailure) in try Self.token(in: snapshot) }

        // Assert
        #expect(decision == .askedForBytes)
        #expect(ended == .requested)
        #expect(token == "s1")
    }

    /// The stored position's token.
    private static func token(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> String? {
        guard case .stored(let record) = try snapshot.streamPosition(), case .streaming(let token) = record.phase else {
            return nil
        }
        return token.rawValue
    }
}

/// A `/sync` server whose first response has its head in (the byte source says so) and holds its body until
/// `release()`; it publishes no body count, as when a yield outruns the rate-limited publication. Later requests wait
/// until cancelled. It records whether the engine asked about the head or cancelled the request first.
private final class HeadFirstServer: RequestSender, ResponseByteSource {
    /// The first response's body.
    private let body: [UInt8]
    /// The instant the response is received at, on the test's manual clock.
    private let receivedAt: ContinuousClock.Instant
    /// The first request and what happened to it.
    private let state = Mutex(HeadFirstState())
    /// Woken by every change of `state`.
    private let changed = ChangeSignal()

    /// A server answering the first request with `body`, received at `receivedAt`.
    init(body: [UInt8], receivedAt: ContinuousClock.Instant) {
        self.body = body
        self.receivedAt = receivedAt
    }

    /// The first `/sync` holds its body until `release()` or its cancellation; a later `/sync` waits until cancelled and
    /// any other endpoint fails as a local fault.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        guard endpoint is Sync else {
            throw .localFault(.unclassifiedTransportOutcome)
        }
        let isFirst = state.withLock { state -> Bool in
            guard state.first == nil else {
                return false
            }
            state.first = options.trace
            return true
        }
        changed.notify()
        guard isFirst else {
            _ = await waitUntil { _ in false }
            throw .cancelled
        }
        let released = await waitUntil { $0.released }
        guard released else {
            state.withLock { state in
                if case .undecided = state.decision {
                    state.decision = .cancelled
                }
            }
            changed.notify()
            throw .cancelled
        }
        do {
            let response = try E.decode(HTTPResponse(status: 200, body: .memory(body)))
            return Received(
                value: response, receivedAt: receivedAt, serverDate: .unknown(.notReportedByServer), trace: RequestTrace(id: options.trace, attempt: 1))
        } catch {
            throw .protocolViolation(error)
        }
    }

    /// Reads go through `send`.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await send(endpoint, scope: scope, options: options.base)
    }

    /// No body count is ever published: waits, as a tracked wait, until the request's task cancels it.
    func forwardReceivedBytes(of trace: TraceID, to receive: @Sendable (Int) -> Void) async {
        await WakeSignal().wait(since: 0)
    }

    /// The first request's head is in; recorded as the engine's decision when it asks first.
    func hasResponseBytes(of trace: TraceID) async -> Bool {
        let isFirst = state.withLock { state -> Bool in
            guard state.first == trace else {
                return false
            }
            if case .undecided = state.decision {
                state.decision = .askedForBytes
            }
            return true
        }
        changed.notify()
        return isFirst
    }

    /// Lets the first response's body through.
    func release() {
        state.withLock { $0.released = true }
        changed.notify()
    }

    /// Returns once the first request was sent (its head is in), or the task is cancelled.
    func waitUntilHeadArrived() async {
        _ = await waitUntil { $0.first != nil }
    }

    /// The engine's first reaction to the yield, once it reacted (or `undecided` when the task was cancelled).
    func waitForDecision() async -> YieldDecision {
        _ = await waitUntil { state in
            if case .undecided = state.decision {
                return false
            }
            return true
        }
        return state.withLock { $0.decision }
    }

    /// Returns true once `isReached` holds, false when the calling task was cancelled first.
    private func waitUntil(_ isReached: (HeadFirstState) -> Bool) async -> Bool {
        while true {
            let generation = changed.generation
            if isReached(state.withLock { $0 }) {
                return true
            }
            if Task.isCancelled {
                return false
            }
            await changed.wait(since: generation)
        }
    }
}

/// What a `HeadFirstServer` knows.
private struct HeadFirstState: Sendable {
    /// The first request's trace.
    var first: TraceID?
    /// Whether its body may go.
    var released = false
    /// The engine's first reaction to the yield.
    var decision = YieldDecision.undecided
}

/// How the engine first reacted to the yield.
private enum YieldDecision: Sendable, Equatable {
    /// Not yet.
    case undecided
    /// It asked whether the request has received a byte.
    case askedForBytes
    /// It cancelled the request.
    case cancelled
}

/// A wakeup with a generation counter whose waits end when the waiting task is cancelled: a waiter that read generation
/// `g` returns as soon as any `notify()` happened after `g`.
private final class ChangeSignal: Sendable {
    /// The generation, the parked waiters and the tickets cancelled before they parked.
    private let state = Mutex(ChangeSignalState())

    /// A signal at generation 0.
    init() {}

    /// The current generation.
    var generation: Int {
        state.withLock { $0.generation }
    }

    /// Advances the generation and wakes every waiter.
    func notify() {
        let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.generation += 1
            let waiting = Array(state.waiters.values)
            state.waiters = [:]
            return waiting
        }
        waiters.forEach { $0.resume() }
    }

    /// Returns once the generation is past `generation`, or the calling task is cancelled.
    func wait(since generation: Int) async {
        let ticket = state.withLock { state -> Int in
            state.nextTicket += 1
            return state.nextTicket
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let resumeNow = state.withLock { state -> Bool in
                    if state.generation != generation || state.cancelled.remove(ticket) != nil {
                        return true
                    }
                    state.waiters[ticket] = continuation
                    return false
                }
                if resumeNow {
                    continuation.resume()
                }
            }
        } onCancel: {
            let waiter = state.withLock { state -> CheckedContinuation<Void, Never>? in
                guard let waiter = state.waiters.removeValue(forKey: ticket) else {
                    state.cancelled.insert(ticket)
                    return nil
                }
                return waiter
            }
            waiter?.resume()
        }
    }
}

/// The state of a `ChangeSignal`.
private struct ChangeSignalState {
    /// Advanced by every `notify()`.
    var generation = 0
    /// Waiters by ticket.
    var waiters: [Int: CheckedContinuation<Void, Never>] = [:]
    /// Tickets whose task was cancelled before they parked.
    var cancelled: Set<Int> = []
    /// The last ticket handed out.
    var nextTicket = 0
}

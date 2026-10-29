import FabricAPI
import FabricCore
import FabricJSON
import FabricSync
import Foundation
import Synchronization

/// A `/sync` server whose every request waits until the test releases its answer, so a test sees the engine's state
/// after each response before the next one exists: no request is answered ahead of the test, and nothing depends on
/// timing. Each answer is stamped with a `receivedAt` the test chooses. Any other endpoint fails as a local fault.
///
/// ```swift
/// server.release(body, receivedAt: instant)   // answers request 1
/// await server.requests(atLeast: 2)           // the engine applied response 1 and asked again
/// ```
final class GatedSyncServer: RequestSender {
    /// The waiting request, the queued answers and the count.
    private let state = Mutex(GatedSyncState())

    /// No requests yet.
    init() {}

    /// Answers the waiting `/sync` request, or the next one, with `body`, stamped `receivedAt`.
    func release(_ body: [UInt8], receivedAt: ContinuousClock.Instant) {
        let answer = GatedAnswer.released(body, receivedAt: receivedAt)
        let waiting = state.withLock { state -> CheckedContinuation<GatedAnswer, Never>? in
            guard let waiting = state.waiting else {
                state.queued.append(answer)
                return nil
            }
            state.waiting = nil
            return waiting
        }
        waiting?.resume(returning: answer)
    }

    /// Returns once at least `count` `/sync` requests have arrived.
    func requests(atLeast count: Int) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let ready = state.withLock { state -> Bool in
                guard state.arrived < count else {
                    return true
                }
                state.arrivalWaiters.append(GatedArrivalWaiter(count: count, continuation: continuation))
                return false
            }
            if ready {
                continuation.resume()
            }
        }
    }

    /// The `/sync` requests so far.
    var syncRequests: Int {
        state.withLock { $0.arrived }
    }

    /// Answers `/sync` once released; fails everything else.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        guard endpoint is Sync else {
            throw .localFault(.unclassifiedTransportOutcome)
        }
        let answer = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<GatedAnswer, Never>) in
                let (queued, arrivals) = state.withLock { state -> (GatedAnswer?, [GatedArrivalWaiter]) in
                    state.arrived += 1
                    let reached = state.arrivalWaiters.filter { $0.count <= state.arrived }
                    state.arrivalWaiters.removeAll { $0.count <= state.arrived }
                    guard state.queued.isEmpty else {
                        return (state.queued.removeFirst(), reached)
                    }
                    guard !Task.isCancelled else {
                        return (.cancelled, reached)
                    }
                    state.waiting = continuation
                    return (nil, reached)
                }
                arrivals.forEach { $0.continuation.resume() }
                if let queued {
                    continuation.resume(returning: queued)
                }
            }
        } onCancel: {
            let waiting = state.withLock { state -> CheckedContinuation<GatedAnswer, Never>? in
                defer { state.waiting = nil }
                return state.waiting
            }
            waiting?.resume(returning: GatedAnswer.cancelled)
        }
        guard case .released(let body, let receivedAt) = answer else {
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
}

/// The server's state.
private struct GatedSyncState {
    /// The request waiting for its answer.
    var waiting: CheckedContinuation<GatedAnswer, Never>?
    /// Answers released before their request arrived.
    var queued: [GatedAnswer] = []
    /// The `/sync` requests so far.
    var arrived = 0
    /// Tests waiting for a number of requests.
    var arrivalWaiters: [GatedArrivalWaiter] = []
}

/// A test waiting for requests.
private struct GatedArrivalWaiter {
    /// The count it waits for.
    let count: Int
    /// Its continuation.
    let continuation: CheckedContinuation<Void, Never>
}

/// One released answer, or the cancellation of the waiting request.
private enum GatedAnswer: Sendable {
    /// The body and when it arrived.
    case released([UInt8], receivedAt: ContinuousClock.Instant)
    /// The request was cancelled first.
    case cancelled
}

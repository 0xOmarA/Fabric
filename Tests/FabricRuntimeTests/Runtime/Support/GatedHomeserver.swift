import FabricAPI
import FabricCore
import FabricJSON
import FabricRuntime
import Foundation
import Synchronization

/// A homeserver for the account runtime whose `/sync` and presence reads wait until the test answers them, while
/// every other request waits until its task is cancelled (as `SilentHomeserver`'s do): the test sees the runtime after
/// each answer before the next request is answered, and nothing depends on timing. A waiting request is an external
/// wait (`gatedHomeserver.request`), as a request on the wire is, so a manual clock's `advance` and `settle` return while
/// it waits; the answer counts the requesting task busy before it resumes.
final class GatedHomeserver: RequestSender {
    /// The waiting requests, the queued answers and the counts.
    private let state = Mutex(GatedHomeserverState())
    /// Stamps each answer's arrival.
    private let time: TimeSource

    /// Nothing waiting; answers arrive at `time`'s readings.
    init(time: TimeSource) {
        self.time = time
    }

    /// Answers the waiting `/sync` request, or the next one, with `body`.
    func releaseSync(_ body: String) {
        release(Array(body.utf8), to: .sync)
    }

    /// Answers the waiting presence read, or the next one, with `body`.
    func answerPresence(_ body: String) {
        release(Array(body.utf8), to: .presence)
    }

    /// Returns once at least `count` requests of `kind` have arrived.
    func requests(atLeast count: Int, of kind: GatedRequest) async {
        await TrackedContinuation.wait { (resumer: TrackedResumer<Void, Never>) in
            let ready = state.withLock { state -> Bool in
                guard state.arrived[kind, default: 0] < count else {
                    return true
                }
                state.arrivalWaiters.append(GatedRequestWaiter(kind: kind, count: count, resumer: resumer))
                return false
            }
            if ready {
                resumer.resume(returning: ())
            }
        }
    }

    /// The requests of `kind` so far.
    func count(of kind: GatedRequest) -> Int {
        state.withLock { $0.arrived[kind, default: 0] }
    }

    /// Answers `/sync` and presence reads once released; holds every other request until it is cancelled.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        let kind: GatedRequest
        switch endpoint {
        case is Sync: kind = .sync
        case is GetPresence: kind = .presence
        default: kind = .other
        }
        let ticket = state.withLock { $0.issue() }
        let answer = await withTaskCancellationHandler {
            await ExternalWait.wait(on: "gatedHomeserver.request") { (resumer: TrackedResumer<GatedReply, Never>) in
                let (queued, arrivals) = state.withLock { state -> (GatedReply?, [GatedRequestWaiter]) in
                    state.arrived[kind, default: 0] += 1
                    let total = state.arrived[kind, default: 0]
                    let reached = state.arrivalWaiters.filter { $0.kind == kind && $0.count <= total }
                    state.arrivalWaiters.removeAll { $0.kind == kind && $0.count <= total }
                    if kind != .other, !state.queued[kind, default: []].isEmpty {
                        return (state.queued[kind, default: []].removeFirst(), reached)
                    }
                    guard !Task.isCancelled else {
                        return (.cancelled, reached)
                    }
                    state.waiting[ticket] = GatedWaiting(kind: kind, resumer: resumer)
                    return (nil, reached)
                }
                arrivals.forEach { $0.resumer.resume(returning: ()) }
                if let queued {
                    resumer.resume(returning: queued)
                }
            }
        } onCancel: {
            state.withLock { $0.waiting.removeValue(forKey: ticket)?.resumer }?.resume(returning: .cancelled)
        }
        guard case .answered(let body) = answer else {
            throw .cancelled
        }
        do {
            let response = try E.decode(HTTPResponse(status: 200, body: .memory(body)))
            return Received(
                value: response, receivedAt: time.continuousNow, serverDate: .unknown(.notReportedByServer),
                trace: RequestTrace(id: options.trace, attempt: 1))
        } catch {
            throw .protocolViolation(error)
        }
    }

    /// Reads go through `send`.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await send(endpoint, scope: scope, options: options.base)
    }

    /// Answers the oldest waiting request of `kind` with `body`, or queues it for the next one.
    private func release(_ body: [UInt8], to kind: GatedRequest) {
        let waiting = state.withLock { state -> TrackedResumer<GatedReply, Never>? in
            guard let ticket = state.waiting.filter({ $0.value.kind == kind }).keys.min(), let waiting = state.waiting.removeValue(forKey: ticket) else {
                state.queued[kind, default: []].append(.answered(body))
                return nil
            }
            return waiting.resumer
        }
        waiting?.resume(returning: .answered(body))
    }
}

/// The kinds of request the server tells apart.
enum GatedRequest: Hashable, Sendable {
    /// `GET /sync`.
    case sync
    /// `GET /presence/{userId}/status`.
    case presence
    /// Anything else, held until cancelled.
    case other
}

/// The server's state.
private struct GatedHomeserverState {
    /// The waiting requests by ticket.
    var waiting: [UInt64: GatedWaiting] = [:]
    /// Answers released before their request arrived, by kind.
    var queued: [GatedRequest: [GatedReply]] = [:]
    /// The requests so far, by kind.
    var arrived: [GatedRequest: Int] = [:]
    /// Tests waiting for requests.
    var arrivalWaiters: [GatedRequestWaiter] = []
    /// The last ticket handed out.
    var last: UInt64 = 0

    /// A new ticket.
    mutating func issue() -> UInt64 {
        last += 1
        return last
    }
}

/// One waiting request.
private struct GatedWaiting {
    /// Its kind.
    let kind: GatedRequest
    /// How to end its wait.
    let resumer: TrackedResumer<GatedReply, Never>
}

/// A test waiting for requests of a kind.
private struct GatedRequestWaiter {
    /// The kind.
    let kind: GatedRequest
    /// The count it waits for.
    let count: Int
    /// How to end its wait.
    let resumer: TrackedResumer<Void, Never>
}

/// An answer, or the cancellation of the request.
private enum GatedReply: Sendable {
    /// A 200 with this body.
    case answered([UInt8])
    /// The request's task was cancelled.
    case cancelled
}

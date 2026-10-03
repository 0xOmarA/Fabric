import FabricAPI
import FabricJSON
import FabricNet
import Foundation
import Synchronization

/// A fake wire: records every request and lets the test play the server, byte by byte when it needs to.
///
/// With a responder, requests the responder answers complete at once; the others queue for the test, which
/// takes them with `next()` and drives them: the head, body bytes, a response, a URL-loading failure. A
/// cancellation by the coordinator completes the exchange the way URLSession does, with `.cancelled`.
final class ScriptedTransport: HTTPTransport, Sendable {
    /// What the transport has seen.
    private let state = Mutex(TransportLog())
    /// Answers requests at once when it returns a reply.
    private let responder: @Sendable (TransportRequest) -> ScriptedReply?

    /// A transport answering through `responder`; by default every request waits for the test.
    init(responder: @escaping @Sendable (TransportRequest) -> ScriptedReply? = { _ in nil }) {
        self.responder = responder
    }

    /// Starts a scripted exchange.
    func start(_ request: TransportRequest, observer: any TransportObserver) -> any TransportHandle {
        let exchange = ScriptedExchange(request: request, observer: observer)
        if let reply = responder(request) {
            state.withLock { $0.requests.append(request) }
            exchange.reply(reply)
            return exchange
        }
        let waiter = state.withLock { state -> CheckedContinuation<ScriptedExchange, Never>? in
            state.requests.append(request)
            guard state.waiters.isEmpty else {
                return state.waiters.removeFirst()
            }
            state.queued.append(exchange)
            return nil
        }
        waiter?.resume(returning: exchange)
        return exchange
    }

    /// Counts flushes.
    func flushConnections() async {
        state.withLock { $0.flushes += 1 }
    }

    /// The next request that waits for the test.
    func next() async -> ScriptedExchange {
        await withCheckedContinuation { (continuation: CheckedContinuation<ScriptedExchange, Never>) in
            let ready = state.withLock { state -> ScriptedExchange? in
                guard state.queued.isEmpty else {
                    return state.queued.removeFirst()
                }
                state.waiters.append(continuation)
                return nil
            }
            if let ready {
                continuation.resume(returning: ready)
            }
        }
    }

    /// Every request started so far.
    var requests: [TransportRequest] {
        state.withLock { $0.requests }
    }

    /// How many times the connections were flushed.
    var flushes: Int {
        state.withLock { $0.flushes }
    }
}

/// One request the test plays the server for.
final class ScriptedExchange: TransportHandle, Sendable {
    /// The request.
    let request: TransportRequest
    /// The coordinator's exchange.
    private let observer: any TransportObserver
    /// Whether it completed and how.
    private let state = Mutex(ExchangeLog())

    /// An exchange of `request`.
    init(request: TransportRequest, observer: any TransportObserver) {
        self.request = request
        self.observer = observer
    }

    /// The coordinator cancelled: completes with `.cancelled` unless it already completed.
    func cancel() {
        let first = state.withLock { state -> Bool in
            guard state.ending == .running else {
                return false
            }
            state.ending = .cancelled
            return true
        }
        if first {
            observer.transportFinished(.cancelled(.started))
        }
    }

    /// How the exchange ended so far.
    var ending: ScriptedEnding {
        state.withLock { $0.ending }
    }

    /// The response head arrives.
    func head() {
        observer.transportReceivedHead()
    }

    /// `count` body bytes arrive.
    func bytes(_ count: Int) {
        observer.transportReceived(byteCount: count)
    }

    /// The request body has sent `total` bytes.
    func sent(_ total: Int64) {
        observer.transportSent(totalBytes: total)
    }

    /// The server answers with `status`, `headers` and `body`.
    func respond(status: Int, headers: [String: String] = [:], body: String = "{}") {
        reply(.respond(status: status, headers: headers, body: Array(body.utf8)))
    }

    /// URL loading fails.
    func fail(_ code: TransportErrorCode, start: RequestStart) {
        reply(.fail(code, start))
    }

    /// Completes with `reply`.
    func reply(_ reply: ScriptedReply) {
        let first = state.withLock { state -> Bool in
            guard state.ending == .running else {
                return false
            }
            state.ending = .completed
            return true
        }
        guard first else {
            return
        }
        switch reply {
        case .respond(let status, let headers, let body):
            observer.transportReceivedHead()
            observer.transportReceived(byteCount: body.count)
            let fields = headers.sorted { $0.key < $1.key }.map { ResponseHeaders.Field(name: $0.key, value: $0.value) }
            observer.transportFinished(.response(TransportResponse(status: status, headers: ResponseHeaders(fields: fields), body: .memory(body))))
        case .fail(let code, let start):
            observer.transportFinished(.failed(code, start))
        }
    }
}

/// How a scripted exchange completes.
enum ScriptedReply: Sendable {
    /// A response.
    case respond(status: Int, headers: [String: String], body: [UInt8])
    /// A URL-loading failure.
    case fail(TransportErrorCode, RequestStart)

    /// `200 {}`.
    static let emptyObject = ScriptedReply.respond(status: 200, headers: [:], body: Array("{}".utf8))
}

/// Whether a scripted exchange ended.
enum ScriptedEnding: Sendable, Equatable {
    /// Still running.
    case running
    /// The test completed it.
    case completed
    /// The coordinator cancelled it.
    case cancelled
}

/// The state of a scripted transport.
private struct TransportLog {
    /// Every request.
    var requests: [TransportRequest] = []
    /// Exchanges waiting for `next()`.
    var queued: [ScriptedExchange] = []
    /// Callers of `next()` waiting for an exchange.
    var waiters: [CheckedContinuation<ScriptedExchange, Never>] = []
    /// Flushes.
    var flushes = 0
}

/// The state of a scripted exchange.
private struct ExchangeLog {
    /// How it ended.
    var ending: ScriptedEnding = .running
}

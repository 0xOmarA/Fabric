import FabricAPI
import FabricCore
import FabricTestTime
import Foundation
import Synchronization

/// A request sender in front of the real coordinator that records every request and can stop the next request
/// of one operation before it is forwarded: the caller never gets an answer and the server never sees it, as
/// when the process is killed after the request bytes were committed but before they went out.
final class GatedSender: RequestSender {
    /// The real sender.
    private let upstream: any RequestSender
    /// The recordings and the armed stop.
    private let state = Mutex(GateState())
    /// The forwarded requests of each operation as counts a test waits on.
    private let counts = Mutex<[OperationID: CountWaiters]>([:])
    /// Fires once when the stopped request arrived.
    let stopped: AsyncStream<Void>
    /// The continuation of `stopped`.
    private let stoppedContinuation: AsyncStream<Void>.Continuation

    /// A sender forwarding to `upstream`.
    init(upstream: any RequestSender) {
        self.upstream = upstream
        (stopped, stoppedContinuation) = AsyncStream.makeStream(of: Void.self)
    }

    /// Stops the next request of `operation` before it is forwarded, until the caller's task ends.
    func stopNext(_ operation: OperationID) {
        state.withLock { $0.stop = operation }
    }

    /// The requests sent for `operation`, in order, with their bodies; a stopped request is not among them.
    func requests(_ operation: OperationID) -> [GatedRequest] {
        state.withLock { $0.recorded.filter { $0.operation == operation } }
    }

    /// Returns once at least `count` requests of `operation` were forwarded (at once when they already were): the
    /// event a test waits for before it settles the scenario around them.
    func untilRequests(_ operation: OperationID, atLeast count: Int) async {
        await counter(of: operation).wait(atLeast: count)
    }

    /// The count of `operation`'s forwarded requests.
    private func counter(of operation: OperationID) -> CountWaiters {
        counts.withLock { counts in
            if let counter = counts[operation] {
                return counter
            }
            let counter = CountWaiters()
            counts[operation] = counter
            return counter
        }
    }

    /// Records and forwards one request, or holds it when it is the armed stop.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        let stop = state.withLock { state in
            guard state.stop == E.operation else {
                state.recorded.append(GatedRequest(operation: E.operation, target: endpoint.target, body: Self.bytes(endpoint.body)))
                return false
            }
            state.stop = nil
            return true
        }
        guard stop else {
            counter(of: E.operation).increment()
            return try await upstream.send(endpoint, scope: scope, options: options)
        }
        stoppedContinuation.yield()
        let (untilCancelled, release) = AsyncStream.makeStream(of: Void.self)
        await withTaskCancellationHandler {
            for await _ in untilCancelled {}
        } onCancel: {
            release.finish()
        }
        throw .cancelled
    }

    /// Reads go through `send`.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await send(endpoint, scope: scope, options: options.base)
    }

    /// The bytes of a JSON body.
    private static func bytes(_ body: RequestBody) -> [UInt8] {
        switch body {
        case .json(let json): json.bytes
        case .form(let form): form.bytes
        case .none, .file: []
        }
    }
}

/// One forwarded request.
struct GatedRequest: Sendable, Equatable {
    /// The operation.
    let operation: OperationID
    /// The request target (path and query).
    let target: String
    /// The body bytes.
    let body: [UInt8]
}

/// What the gated sender keeps.
private struct GateState {
    /// Every forwarded request, in order.
    var recorded: [GatedRequest] = []
    /// The operation whose next request is stopped.
    var stop: OperationID?
}

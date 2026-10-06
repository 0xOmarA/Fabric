import FabricAPI
import FabricCore
import Foundation
import Synchronization

/// A request sender in front of the real coordinator that records the bodies of every request and can hold the
/// `n`-th request of one operation after the server answered it: the caller never sees the answer, as when the
/// process is killed between a backup chunk's `PUT` and its recording transaction.
final class ChunkHoldingSender: RequestSender {
    /// The real sender.
    private let upstream: any RequestSender
    /// The recordings and the armed hold.
    private let state = Mutex(ChunkHoldingState())
    /// Fires once when the held request was answered by the server.
    let held: AsyncStream<Void>
    /// The continuation of `held`.
    private let heldContinuation: AsyncStream<Void>.Continuation

    /// A sender forwarding to `upstream`.
    init(upstream: any RequestSender) {
        self.upstream = upstream
        (held, heldContinuation) = AsyncStream.makeStream(of: Void.self)
    }

    /// Holds the `ordinal`-th request of `operation` from now on (1 is the next one) after the server answered it,
    /// until the caller's task ends.
    func hold(_ operation: OperationID, ordinal: Int) {
        state.withLock { $0.hold = ArmedHold(operation: operation, remaining: ordinal) }
    }

    /// The bodies sent for `operation`, in order.
    func bodies(_ operation: OperationID) -> [[UInt8]] {
        state.withLock { $0.recorded.filter { $0.operation == operation }.map(\.body) }
    }

    /// How many requests of `operation` were sent.
    func count(_ operation: OperationID) -> Int {
        state.withLock { $0.recorded.filter { $0.operation == operation }.count }
    }

    /// Records and forwards one request.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        let hold = state.withLock { state in
            let body: [UInt8] =
                switch endpoint.body {
                case .json(let json): json.bytes
                case .form(let form): form.bytes
                case .none, .file: []
                }
            state.recorded.append(ChunkRecord(operation: E.operation, body: body))
            guard let armed = state.hold, armed.operation == E.operation else {
                return false
            }
            guard armed.remaining == 1 else {
                state.hold = ArmedHold(operation: armed.operation, remaining: armed.remaining - 1)
                return false
            }
            state.hold = nil
            return true
        }
        let received = try await upstream.send(endpoint, scope: scope, options: options)
        guard hold else {
            return received
        }
        heldContinuation.yield()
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
}

/// One recorded request.
private struct ChunkRecord {
    /// The operation.
    let operation: OperationID
    /// The JSON or form body.
    let body: [UInt8]
}

/// A hold waiting for its request.
private struct ArmedHold {
    /// The operation.
    let operation: OperationID
    /// Requests of it until the held one, counting the held one.
    let remaining: Int
}

/// What the sender keeps.
private struct ChunkHoldingState {
    /// Every request, in order.
    var recorded: [ChunkRecord] = []
    /// The armed hold.
    var hold: ArmedHold?
}

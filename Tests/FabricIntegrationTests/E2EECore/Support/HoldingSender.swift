import FabricAPI
import FabricCore
import Foundation
import Synchronization

/// A request sender in front of the real coordinator that records the bodies of chosen operations and can
/// hold one request after the server answered it: the caller never sees the answer, as when the process is
/// killed between the response and its recording transaction.
final class HoldingSender: RequestSender {
    /// The real sender.
    private let upstream: any RequestSender
    /// The recordings and the armed hold.
    private let state = Mutex(HoldingState())
    /// Fires once when the held request was answered by the server.
    let held: AsyncStream<Void>
    /// The continuation of `held`.
    private let heldContinuation: AsyncStream<Void>.Continuation

    /// A sender forwarding to `upstream`.
    init(upstream: any RequestSender) {
        self.upstream = upstream
        (held, heldContinuation) = AsyncStream.makeStream(of: Void.self)
    }

    /// Holds the next request of `operation` after the server answered it, until the caller's task ends.
    func holdNext(_ operation: OperationID) {
        state.withLock { $0.hold = operation }
    }

    /// The bodies sent for `operation`, in order, with their request targets.
    func requests(_ operation: OperationID) -> [RecordedRequest] {
        state.withLock { $0.recorded.filter { $0.operation == operation } }
    }

    /// Records and forwards one request.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        let hold = state.withLock { state in
            state.recorded.append(RecordedRequest(operation: E.operation, target: endpoint.target, body: Self.bytes(endpoint.body)))
            guard state.hold == E.operation else {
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

    /// The bytes of a JSON body.
    private static func bytes(_ body: RequestBody) -> [UInt8] {
        switch body {
        case .json(let json): json.bytes
        case .form(let form): form.bytes
        case .none, .file: []
        }
    }
}

/// One recorded request.
struct RecordedRequest: Sendable, Equatable {
    /// The operation.
    let operation: OperationID
    /// The request target (path and query).
    let target: String
    /// The body bytes.
    let body: [UInt8]
}

/// What the holding sender keeps.
private struct HoldingState {
    /// Every request, in order.
    var recorded: [RecordedRequest] = []
    /// The operation whose next request is held.
    var hold: OperationID?
}

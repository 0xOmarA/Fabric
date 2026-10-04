import FabricAPI
import FabricCore
import FabricJSON
import Foundation
import Synchronization

/// A homeserver for the to-device outbox: it accepts every `PUT /sendToDevice` and records its target and
/// body, can keep the caller waiting after it recorded one (the server stored the message, the process died
/// before the answer was recorded), and refuses every other request.
final class ToDeviceServer: RequestSender {
    /// The recordings and the armed hold.
    private let state = Mutex(ToDeviceServerState())
    /// Fires once when the held request was recorded.
    let held: AsyncStream<Void>
    /// The continuation of `held`.
    private let heldContinuation: AsyncStream<Void>.Continuation

    /// An empty server.
    init() {
        (held, heldContinuation) = AsyncStream.makeStream(of: Void.self)
    }

    /// Holds the next `PUT /sendToDevice` after recording it, until the caller's task ends.
    func holdNextPut() {
        state.withLock { $0.hold = true }
    }

    /// Every recorded `PUT`, in order.
    var puts: [ToDevicePutRecord] {
        state.withLock { $0.puts }
    }

    /// Records a `PUT /sendToDevice` and answers `{}`; refuses everything else.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        guard E.operation == .sendToDevice, case .json(let body) = endpoint.body else {
            throw .rejected(.unrecognized, status: 400)
        }
        let hold = state.withLock { state in
            state.puts.append(ToDevicePutRecord(target: endpoint.target, body: body.bytes))
            defer { state.hold = false }
            return state.hold
        }
        if hold {
            heldContinuation.yield()
            let (untilCancelled, release) = AsyncStream.makeStream(of: Void.self)
            await withTaskCancellationHandler {
                for await _ in untilCancelled {}
            } onCancel: {
                release.finish()
            }
            throw .cancelled
        }
        do throws(ResponseDecodingError) {
            let value = try E.decode(HTTPResponse(status: 200, body: .memory(Array("{}".utf8))))
            return Received(value: value, receivedAt: .now, serverDate: .unknown(.notReportedByServer), trace: RequestTrace(id: options.trace, attempt: 1))
        } catch {
            throw .protocolViolation(error)
        }
    }

    /// Reads go through `send`.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await send(endpoint, scope: scope, options: options.base)
    }
}

/// One recorded `PUT`.
struct ToDevicePutRecord: Sendable, Equatable {
    /// The request target, with the event type and transaction ID.
    let target: String
    /// The body bytes.
    let body: [UInt8]
}

/// What the server keeps.
private struct ToDeviceServerState {
    /// Every `PUT`, in order.
    var puts: [ToDevicePutRecord] = []
    /// Whether the next `PUT` is held.
    var hold = false
}

package import FabricAPI
import FabricCore
import FabricJSON
import FabricTestTime

/// The server as the request coordinator a component under test takes: an endpoint becomes a `ServerRequest` of the
/// scope's caller, the reply a decoded `Received` value stamped on the server's clock, or the `NetworkFailure` its
/// status or fault stands for (`ServerAnswerClassification`). The coordinator's own admission, single flight,
/// negative cache and retries are FabricNet's; compositions that need them use `MemoryTransport`.
extension MemoryHomeserver: RequestSender {
    /// Sends the endpoint's request and waits for the server's reply; a parked request is a tracked wait, and the
    /// caller's cancellation, or its incarnation's death, is `NetworkFailure.cancelled`.
    package func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions)
        async throws(NetworkFailure) -> Received<E.Response>
    {
        let reply = await exchange(ServerRequest(endpoint, scope: scope))
        let delivered: DeliveredResponse
        switch reply {
        case .answered(let response): delivered = response
        case .failed(let fault): throw ServerAnswerClassification.failure(fault, effect: E.effect)
        case .refused: throw .cancelled
        }
        guard (200..<300).contains(delivered.status) else {
            throw ServerAnswerClassification.failure(status: delivered.status, body: delivered.body)
        }
        let value: E.Response
        do throws(ResponseDecodingError) {
            value = try E.decode(
                HTTPResponse(status: delivered.status, headers: delivered.headers, body: .memory(delivered.body)))
        } catch {
            throw .protocolViolation(error)
        }
        return Received(
            value: value, receivedAt: time.timeSource.continuousNow, serverDate: delivered.serverDate,
            trace: RequestTrace(id: options.trace, attempt: 1))
    }

    /// The same path as `send`: the server has no single flight, negative cache or retry of its own.
    package func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions)
        async throws(NetworkFailure) -> Received<E.Response>
    {
        try await send(endpoint, scope: scope, options: options.base)
    }
}

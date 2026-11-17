package import FabricAPI
package import FabricCore
import FabricJSON

/// The server as the request coordinator a component under test takes, on the component's own clock: an endpoint
/// becomes a `ServerRequest` of the scope's caller, the reply a decoded `Received` value stamped with `time`, the
/// caller's source, or the `NetworkFailure` its status or fault stands for (`ServerAnswerClassification`).
///
/// `Received.receivedAt` is compared with the component's own `continuousNow` (arrival classification, the 120 s
/// rules, observation windows), so it is read from the source the component runs on, never from the server clock:
/// two manual clocks are anchored at their own creation, so instants of different sources differ by real time. The
/// server clock still dates the answer (`serverDate`). The coordinator's own admission, single flight, negative
/// cache and retries are FabricNet's; compositions that need them use `MemoryTransport`.
///
/// ```swift
/// let client = ManualTimeSource()
/// let sender = server.sender(time: client.timeSource)
/// let versions = try await sender.send(GetVersions(), scope: scope, options: options)
/// ```
package struct MemoryHomeserverSender: RequestSender {
    /// The server the requests go to.
    package let server: MemoryHomeserver
    /// The caller's clocks: they stamp `Received.receivedAt`.
    package let time: TimeSource

    /// A sender to `server` stamping receipts with `time`, the source of the component under test.
    package init(server: MemoryHomeserver, time: TimeSource) {
        self.server = server
        self.time = time
    }

    /// Sends the endpoint's request and waits for the server's reply; a parked request is a tracked wait, and the
    /// caller's cancellation, or its incarnation's death, is `NetworkFailure.cancelled`.
    package func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions)
        async throws(NetworkFailure) -> Received<E.Response>
    {
        let reply = await server.exchange(ServerRequest(endpoint, scope: scope))
        let delivered: DeliveredAnswer
        switch reply {
        case .answered(let response): delivered = response
        case .failed(let fault): throw ServerAnswerClassification.failure(fault, effect: E.effect)
        case .refused: throw .cancelled
        }
        guard (200..<300).contains(delivered.status) else {
            throw ServerAnswerClassification.failure(
                status: delivered.status, headers: delivered.headers, body: delivered.body, family: EndpointFamily.of(endpoint))
        }
        let value: E.Response
        do throws(ResponseDecodingError) {
            value = try E.decode(
                HTTPResponse(status: delivered.status, headers: delivered.headers, body: .memory(delivered.body)))
        } catch {
            throw .protocolViolation(error)
        }
        return Received(
            value: value, receivedAt: time.continuousNow, serverDate: delivered.serverDate,
            trace: RequestTrace(id: options.trace, attempt: 1))
    }

    /// The same path as `send`: the server has no single flight, negative cache or retry of its own.
    package func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions)
        async throws(NetworkFailure) -> Received<E.Response>
    {
        try await send(endpoint, scope: scope, options: options.base)
    }
}

extension MemoryHomeserver {
    /// A `RequestSender` to this server for a component on `time`, the component's own source (the test's client
    /// clock), which stamps its receipts.
    package func sender(time: TimeSource) -> MemoryHomeserverSender {
        MemoryHomeserverSender(server: self, time: time)
    }
}

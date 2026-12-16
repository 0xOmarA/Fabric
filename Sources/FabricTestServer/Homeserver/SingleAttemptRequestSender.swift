package import FabricAPI

/// A test sender that handles reads exactly once through its scripted send path.
/// Doubles that model retries, caching or coalescing implement RequestSender directly.
package protocol SingleAttemptRequestSender: RequestSender {}

extension SingleAttemptRequestSender {
    /// Forward the endpoint, scope and base options unchanged, including the trace.
    package func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions)
        async throws(NetworkFailure) -> Received<E.Response>
    {
        try await send(endpoint, scope: scope, options: options.base)
    }
}

internal import FabricAPI

/// Whether a failed chunk request spends its rooms' attempts (`BootstrapPlanStore.attemptLimit`).
///
/// The limit exists so a chunk that can never succeed leaves its rooms to the stream and repair instead of holding
/// the job in a loop, while an interruption must spend nothing, or a bootstrap interrupted more often than the
/// limit would leave its rooms at `summaryTypes` coverage (DC 6.5, C82). The line between the two is whether the
/// server answered this request: a definitive answer about the chunk would come back the same on every retry, so
/// it spends an attempt; a failure of the path, the session or the server's availability says nothing about the
/// chunk and will clear on its own, so it spends none.
///
/// ```swift
/// switch BootstrapAttemptCharge(error) {
/// case .spent: await returnFailed(planned)
/// case .spared: await returnToPending(planned)
/// }
/// ```
internal enum BootstrapAttemptCharge: Equatable {
    /// The server answered the chunk with a failure: each room spends an attempt.
    case spent
    /// The request was interrupted or the failure lies outside the chunk: no attempt is spent.
    case spared

    /// The charge of a chunk request that failed with `failure`.
    ///
    /// - A definitive 4xx (`rejected`, which includes 501), a 2xx that does not decode and an unencodable request
    ///   are answers about this request, repeated identically on every retry: spent.
    /// - 500 is the server's own failure computing this response, such as one room's snapshot it cannot build:
    ///   spent. Every other 5xx describes the server's availability or the path to it (a gateway, Cloudflare's
    ///   origin errors, a captive portal, a full disk) and clears without any change to the chunk: spared.
    /// - Connectivity, an unknown outcome, rate limiting, a cancellation and the session's credentials (rejected,
    ///   ended, restricted, or asking for user-interactive auth) are about the network or the account, not the
    ///   chunk: spared (an ended session exits the job through its backoff).
    init(_ failure: NetworkFailure) {
        switch failure {
        case .rejected, .protocolViolation, .localFault:
            self = .spent
        case .serverUnavailable(let status):
            self = status == Self.internalServerError ? .spent : .spared
        case .connectivity, .outcomeUnknown, .rateLimited, .authentication, .interactiveAuthRequired, .cancelled:
            self = .spared
        }
    }

    /// HTTP 500 Internal Server Error.
    private static let internalServerError = 500
}

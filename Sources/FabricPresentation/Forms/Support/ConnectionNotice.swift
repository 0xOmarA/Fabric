package import FabricAPI
package import FabricAccount

/// Why a request a form made did not complete, reduced to what the user can act on (ES 1.2.2).
///
/// Forms keep these typed values in their state and the view turns them into one sentence each; no form ever
/// shows a raw error description or keeps a spinner after the request ended.
///
/// ```swift
/// do { try await gateway.rename(name) } catch { state = .failed(ConnectionNotice(error)) }
/// ```
nonisolated package enum ConnectionNotice: Sendable, Equatable {
    /// No network path, DNS, TLS or connect failure: nothing reached the server.
    case offline
    /// The request may have been processed but no answer arrived.
    case noAnswer
    /// The server asked the client to wait.
    case rateLimited(retryAfter: Duration?)
    /// The server answered with a server error.
    case serverUnavailable
    /// The server answered with something Fabric cannot read.
    case unreadableAnswer
    /// The server refused the request with this definitive answer.
    case refused(MatrixErrorKind)
    /// The session ended or needs the user before this request can be made.
    case sessionNeedsAttention
    /// The server refused it because it locked or suspended the account (`M_USER_LOCKED`, `M_USER_SUSPENDED`): which
    /// one, when the refusal or the account's owner names it (ES 1.4.5; CR-W12-72).
    case accountRestricted(AccountRestriction?)
    /// The request was cancelled.
    case cancelled
    /// A fault inside Fabric.
    case internalFault
    /// The server asks for authentication the sheet can never finish, so the operation ended without asking: nothing
    /// changed (EI 1.9).
    case authenticationUnavailable(UIAImpasse)

    /// The notice a classified failure stands for.
    package init(_ failure: NetworkFailure) {
        switch failure {
        case .connectivity: self = .offline
        case .outcomeUnknown: self = .noAnswer
        case .rateLimited(let retryAfter): self = .rateLimited(retryAfter: retryAfter)
        case .serverUnavailable: self = .serverUnavailable
        case .authentication(.accountRestricted(let restriction, _)): self = .accountRestricted(restriction)
        case .authentication, .interactiveAuthRequired: self = .sessionNeedsAttention
        case .rejected(let kind, _): self = .refused(kind)
        case .protocolViolation: self = .unreadableAnswer
        case .cancelled: self = .cancelled
        case .localFault: self = .internalFault
        }
    }
}

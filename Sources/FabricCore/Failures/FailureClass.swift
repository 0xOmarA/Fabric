/// The one classification of a failure, made where it happens; the key of `RetryPolicy.decide`
/// (backbone 5.1, 5.2, B5). Logged `.public` (7.2); persisted as `name` (`last_failure` columns).
package enum FailureClass: Sendable, Hashable {
    /// No path, DNS, TLS or connect failure before the request left.
    case connectivity
    /// The request may have been processed (timeout or connection loss after sending).
    case outcomeUnknown
    /// HTTP 429 or `M_LIMIT_EXCEEDED`, with the server's delay when it sent one (`Retry-After` header,
    /// else `retry_after_ms`).
    case rateLimited(retryAfter: Duration?)
    /// 5xx or 52x.
    case serverTransient
    /// A 2xx whose body does not decode.
    case protocolViolation
    /// A storage failure that resolves by itself (I/O, busy, rebuildable projection, unavailable key).
    case storageTransient
    /// The disk is full.
    case storageFull
    /// The access token was rejected for this credential generation.
    case credentialsRejected
    /// The session ended (soft logout, device revoked, not signed in).
    case sessionEnded
    /// The user must act (UIA challenge, locked or suspended account).
    case needsUser
    /// A definitive rejection.
    case permanent
    /// This process no longer owns the store.
    case ownershipLost
    /// The store cannot be written by this build or at all (corruption, schema too new).
    case storageFatal
    /// A Fabric bug.
    case localFault

    /// The persisted case name.
    package var name: FailureClassName {
        switch self {
        case .connectivity: .connectivity
        case .outcomeUnknown: .outcomeUnknown
        case .rateLimited: .rateLimited
        case .serverTransient: .serverTransient
        case .protocolViolation: .protocolViolation
        case .storageTransient: .storageTransient
        case .storageFull: .storageFull
        case .credentialsRejected: .credentialsRejected
        case .sessionEnded: .sessionEnded
        case .needsUser: .needsUser
        case .permanent: .permanent
        case .ownershipLost: .ownershipLost
        case .storageFatal: .storageFatal
        case .localFault: .localFault
        }
    }
}

/// The case name of a `FailureClass` as persisted in `last_failure` columns.
package enum FailureClassName: String, Sendable, Hashable, CaseIterable {
    /// `connectivity`.
    case connectivity
    /// `outcomeUnknown`.
    case outcomeUnknown
    /// `rateLimited`.
    case rateLimited
    /// `serverTransient`.
    case serverTransient
    /// `protocolViolation`.
    case protocolViolation
    /// `storageTransient`.
    case storageTransient
    /// `storageFull`.
    case storageFull
    /// `credentialsRejected`.
    case credentialsRejected
    /// `sessionEnded`.
    case sessionEnded
    /// `needsUser`.
    case needsUser
    /// `permanent`.
    case permanent
    /// `ownershipLost`.
    case ownershipLost
    /// `storageFatal`.
    case storageFatal
    /// `localFault`.
    case localFault
}

/// Whether a request may be repeated blindly (backbone 4.3 `StepPlacement.remote`, 4.6).
package enum RequestIdempotency: Sendable, Hashable {
    /// Repeating the request has the same effect (reads, transaction-ID `PUT`s, value `PUT`s).
    case idempotent
    /// After an unknown outcome, a read-back must show whether the effect exists before a retry.
    case requiresVerification
}

package import FabricCore

/// Every failure of a Client-Server request (backbone 5.1). FabricNet classifies each request exactly
/// once, looking at the HTTP status before the body, so an HTML 429 or 502 from a proxy classifies
/// correctly; the error code refines 4xx only.
package enum NetworkFailure: Error, Sendable, Equatable {
    /// No path, DNS failure, TLS failure, or connect failure before the request was sent.
    case connectivity(ConnectivityFailure)
    /// The request may have been processed (timeout or connection loss after sending).
    case outcomeUnknown(OutcomeUnknownCause)
    /// HTTP 429 or `M_LIMIT_EXCEEDED`; the delay is `Retry-After`, else `retry_after_ms`, else absent.
    case rateLimited(retryAfter: Duration?)
    /// 5xx, 52x, or an unparseable error page with a 5xx status.
    case serverUnavailable(status: Int)
    /// The token was rejected or the session ended.
    case authentication(AuthenticationFailure)
    /// 401 with UIA flows.
    case interactiveAuthRequired(UIAChallenge)
    /// A definitive 4xx answer.
    case rejected(MatrixErrorKind, status: Int)
    /// A 2xx whose body does not decode.
    case protocolViolation(ResponseDecodingError)
    /// The calling task was cancelled.
    case cancelled
    /// A Fabric bug (unencodable request).
    case localFault(LocalFault)

    /// The policy key of the failure (backbone 5.1), or `nil` for a cancellation, which no policy
    /// handles: it is never retried and is logged at `debug`.
    package var failureClass: FailureClass? {
        switch self {
        case .connectivity: .connectivity
        case .outcomeUnknown: .outcomeUnknown
        case .rateLimited(let retryAfter): .rateLimited(retryAfter: retryAfter)
        case .serverUnavailable: .serverTransient
        case .authentication(let failure): failure.failureClass
        case .interactiveAuthRequired: .needsUser
        case .rejected: .permanent
        case .protocolViolation: .protocolViolation
        case .cancelled: nil
        case .localFault: .localFault
        }
    }
}

/// Why a request never reached the server (or provably did not).
package enum ConnectivityFailure: Sendable, Hashable {
    /// No network path (`notConnectedToInternet`, `dataNotAllowed`, `internationalRoamingOff`).
    case noPath
    /// The host name did not resolve (`cannotFindHost`, `dnsLookupFailed`).
    case dns
    /// The server refused the connection (`cannotConnectToHost`).
    case refused
    /// The TLS handshake or certificate check failed.
    case tls(TLSFailure)
    /// The connection attempt timed out before the request left (`timedOut` without a request start).
    case connectTimeout
    /// The response was lost after the request started, for a request with no side effect (a read).
    case lostAfterSend
    /// A network epoch (wake, path restored, primary interface changed) cancelled this read before its first
    /// response byte, or after its bytes had stopped for 5 s (ES 1.3.7). The caller reissues at once, which
    /// opens a new connection. Added by W3.1 as a change record (backbone 10.5): ES 1.3.7 names the case,
    /// FabricAPI had not declared it.
    case networkChanged
}

/// How a TLS handshake failed.
package enum TLSFailure: Sendable, Hashable {
    /// `secureConnectionFailed`: the handshake did not complete.
    case handshake
    /// The server certificate has expired or is not yet valid.
    case certificateDate
    /// The certificate does not match the host, has an unknown root or is otherwise untrusted.
    case certificateUntrusted
    /// The server sent no certificate or one that cannot be parsed.
    case certificateInvalid
    /// The server requires a client certificate.
    case clientCertificateRequired
}

/// What is known about a request that may have been processed.
package enum OutcomeUnknownCause: Sendable, Hashable {
    /// The deadline passed after the request started.
    case timedOutAfterSend
    /// The connection dropped after the request started.
    case connectionLostAfterSend
    /// The response ended before its declared length or was unparseable at the transport level.
    case truncatedResponse
}

/// A failure that is Fabric's own bug.
package enum LocalFault: Sendable, Hashable {
    /// The request could not be turned into a URL.
    case unbuildableRequest(RequestBuildError)
    /// The request body could not be read from its staged file.
    case unreadableStagedFile
    /// The transport reported an outcome the classifier has no rule for.
    case unclassifiedTransportOutcome
    /// The endpoint and the scope disagree about the host (ES 1.2.8): an identity endpoint outside an `identityServer`
    /// scope, or another endpoint inside one, or an identity endpoint that names a homeserver credential. Refused
    /// before any byte is sent, so no request reaches the wrong server with the wrong token.
    case misroutedRequest
    /// An identity endpoint that requires the identity token was sent in an `identityServer` scope without one.
    case missingIdentityToken
}

/// Authentication outcomes as the transport sees them; the credential layer (EI) decides the rest.
package enum AuthenticationFailure: Sendable, Hashable {
    /// `M_UNKNOWN_TOKEN` (either `soft_logout` value) or a 401 without a Matrix body, for this token
    /// generation.
    case tokenRejected(generation: CredentialGeneration, softLogout: SoftLogout)
    /// The token endpoint answered `invalid_grant` for the refresh token.
    case refreshRejected
    /// `M_USER_LOCKED` or `M_USER_SUSPENDED`, with the error's `error` text: the server's reason, which the locked
    /// views and the suspended card quote and the registry stores with a lock (DESIGN 3.20.5, 3.20.6; CR-W12-72).
    case accountRestricted(AccountRestriction, reason: ServerMessage?)
    /// No credentials can be attached: the account is soft logged out, retired or logging out (EI 1.10).
    case notSignedIn
    /// An identity server answered 401 (`M_UNAUTHORIZED`, identity-service-api.md "Authentication"): the identity
    /// token of the request's `identityServer` scope is missing, expired or unknown there. The identity session
    /// registers again; the homeserver's credentials are never involved (ES 1.3.7, EI 1.37).
    case identityTokenRejected

    /// The policy key of the failure.
    package var failureClass: FailureClass {
        switch self {
        case .tokenRejected: .credentialsRejected
        case .refreshRejected, .notSignedIn: .sessionEnded
        case .accountRestricted: .needsUser
        case .identityTokenRejected: .permanent
        }
    }
}

/// The `soft_logout` flag of `M_UNKNOWN_TOKEN`.
package enum SoftLogout: Sendable, Hashable {
    /// `soft_logout: true`: the session can be re-authenticated on the same device.
    case soft
    /// `soft_logout: false` or absent (the spec default): the device is gone.
    case hard
}

/// Why an account is restricted.
package enum AccountRestriction: Sendable, Hashable {
    /// `M_USER_LOCKED`.
    case locked
    /// `M_USER_SUSPENDED`.
    case suspended
}

/// What the credential layer concluded after a rejected token (produced by EI).
package enum CredentialRecovery: Sendable, Equatable {
    /// A newer token exists (another refresh or a re-read); retry with it.
    case retry(with: CredentialGeneration)
    /// This process does not own the account; wait for the owner's refresh.
    case waitForOwner
    /// The owner's refresh failed transiently with this failure; the caller's policy retries later.
    case retryLater(NetworkFailure)
    /// `soft_logout: true` (or a softly expired refresh token): re-authenticate as the same user and
    /// device; store, keys and device ID are kept (EI 1.11).
    case softLoggedOut
    /// The server destroyed the device (`soft_logout` false confirmed by `whoami`, `invalid_grant`,
    /// refresh-token reuse revocation): the store is retired read-only and byte-identical; signing in again
    /// creates a new device that salvages the old inbound sessions (EI 1.11). Nothing is deleted.
    case deviceRevoked
}

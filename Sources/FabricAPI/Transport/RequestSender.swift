package import FabricCore

/// Whose credentials and base URL a request uses.
package enum RequestScope: Sendable, Hashable {
    /// A signed-in account.
    case account(AccountKey)
    /// Before an account exists: discovery, login, registration, OAuth registration and token exchange.
    case anonymous(HomeserverURL)
    /// A token that no stored credential generation holds: the `whoami` that names the user of an OAuth
    /// sign-in before its store exists, the continuity check of a soft-logout re-authentication before its
    /// tokens are stored, and the refresher's `whoami` confirmation of a definitive refresh answer (EI 1.9 to
    /// 1.11). The token is attached as it is, and its rejection is returned to the caller as a `rejected`
    /// failure without ever reaching `CredentialSource`, so the refresher's own confirmation cannot ask the
    /// refresher to refresh again. Added by W4.3 as a change record (backbone 10.5): the frozen enum had no way
    /// to send a token that the credential store does not hold.
    case provisional(ProvisionalCredential)
    /// An identity server of an account (ES 1.2.8, 1.3.7): the request goes to that server's base URL only, carries
    /// the identity token the scope holds as `Authorization: Bearer` and never the homeserver's token, and a 401
    /// comes back as `.authentication(.identityTokenRejected)` without ever reaching `CredentialSource`. Only
    /// `IdentityServiceEndpoint`s are sent in it, and no identity endpoint is sent in any other scope. Added by the
    /// identity-server repairs (A10) as a change record (backbone 10.5): the frozen enum had no scope for a host
    /// other than the homeserver with a token of its own.
    case identityServer(IdentityServerScope)
}

/// A homeserver and a token used outside the credential store (`RequestScope.provisional`).
///
/// Equality compares the homeserver and the token; the hash covers only the homeserver, so equal values hash
/// equally without the token ever choosing a hash bucket.
package struct ProvisionalCredential: Sendable, Hashable {
    /// The homeserver the token belongs to.
    package let homeserver: HomeserverURL
    /// The token attached to the request.
    package let token: AccessToken

    /// The token `token` at `homeserver`.
    package init(homeserver: HomeserverURL, token: AccessToken) {
        self.homeserver = homeserver
        self.token = token
    }

    /// Hashes the homeserver only.
    package func hash(into hasher: inout Hasher) {
        hasher.combine(homeserver)
    }
}

/// Ordering inside a rate class.
package enum RequestPriority: Int, Sendable, Hashable, Comparable {
    /// Back-fill, server facts, pruning.
    case maintenance = 0
    /// Speculative: prefetch beyond the viewport.
    case prefetch = 1
    /// Visible content: thumbnails and avatars on screen, open timeline pages.
    case visible = 2
    /// A user action is waiting.
    case userInitiated = 3

    /// Orders by raw value.
    package static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// Which remote server a request's success depends on, for the per-server breakers.
package enum RemoteDependency: Sendable, Hashable {
    /// Only the user's homeserver.
    case homeserverOnly
    /// A federated server (remote media, a remote user's profile or keys).
    case remoteServer(ServerName)
}

/// What to do while the network path is unsatisfied.
package enum OfflineBehavior: Sendable, Hashable {
    /// Wait for a satisfied path; attempts are not counted meanwhile (backbone 4.6).
    case waitForPath
    /// Fail with `.connectivity(.noPath)` at once (UI probes that must not hang, such as discovery).
    case failImmediately
}

/// Options for any request; the caller owns retries.
package struct SendOptions: Sendable, Hashable {
    /// Priority inside the endpoint's rate class.
    package let priority: RequestPriority
    /// Remote dependency for the breakers.
    package let dependency: RemoteDependency
    /// Offline behaviour.
    package let whenOffline: OfflineBehavior
    /// Correlation with the caller's work (intent, sync request, view).
    package let trace: TraceID
    /// The most of an answer the caller will read (FabricNet's `ResponseBounds`).
    package let answerLimit: AnswerLimit

    /// Options for one request.
    package init(
        priority: RequestPriority = .userInitiated, dependency: RemoteDependency = .homeserverOnly,
        whenOffline: OfflineBehavior = .waitForPath, trace: TraceID, answerLimit: AnswerLimit = .kindBound
    ) {
        self.priority = priority
        self.dependency = dependency
        self.whenOffline = whenOffline
        self.trace = trace
        self.answerLimit = answerLimit
    }
}

/// How large an answer the caller of one request reads (hostile-input audit A11).
package enum AnswerLimit: Sendable, Hashable {
    /// The bound of the request's kind, from FabricNet's one table (`ResponseBounds`).
    case kindBound
    /// At most this many bytes, or the kind's bound when that is smaller: the exchange is cut one byte past it and
    /// fails as `ResponseDecodingError.tooLarge(limit:)` with this limit (an agent's attachment read, 4 MiB).
    case atMost(bytes: Int)
}

/// Whether the coordinator retries a read itself.
package enum CoordinatorRetry: Sendable, Hashable {
    /// Return the first failure; the caller decides.
    case callerOwned
    /// Retry under the central policy with this profile until success, a non-retryable class, or
    /// cancellation.
    case retryRead(RetryProfile)
    /// Return the first failure that is not a rate limit; a rate limit (429, `M_LIMIT_EXCEEDED`) waits the server's
    /// delay at admission and goes again, until success, another failure or cancellation: a read the person asked for
    /// (a search as they type) whose other failures the caller shows, which the server's limit only slows down.
    case waitOutRateLimits
}

/// Whether failures of a read are remembered.
package enum NegativeCaching: Sendable, Hashable {
    /// Not cached.
    case off
    /// Cached under this key with backoff 1 min doubling to 6 h (backbone 4.6).
    case key(NegativeCacheKey)
}

/// Remote resources whose failed lookups are cached.
package enum NegativeCacheKey: Sendable, Hashable {
    /// A user's profile.
    case profile(UserId)
    /// A media resource (original or a thumbnail bucket).
    case media(MediaCacheKey)
    /// A room summary or preview by ID or alias.
    case roomSummary(RoomOrAlias)
    /// A URL preview.
    case urlPreview(PreviewKey)
    /// A remote server's public room directory.
    case publicRooms(ServerName)
    /// A user's device keys (EI uses it for users whose servers keep failing).
    case deviceKeys(UserId)
    /// `.well-known/matrix/client` of a server name during discovery.
    case wellKnown(ServerName)
}

/// Options for reads.
package struct ReadOptions: Sendable, Hashable {
    /// Common options.
    package let base: SendOptions
    /// Retry ownership.
    package let retry: CoordinatorRetry
    /// Negative caching.
    package let negativeCaching: NegativeCaching

    /// Options for one read.
    package init(base: SendOptions, retry: CoordinatorRetry = .callerOwned, negativeCaching: NegativeCaching = .off) {
        self.base = base
        self.retry = retry
        self.negativeCaching = negativeCaching
    }
}

/// The correlation of one request: the caller's trace plus the attempt number of this try.
package struct RequestTrace: Sendable, Hashable {
    /// The correlation ID of the caller's work.
    package let id: TraceID
    /// The 1-based attempt number of this request.
    package let attempt: Int

    /// The trace of `attempt` of the work `id`.
    package init(id: TraceID, attempt: Int) {
        self.id = id
        self.attempt = attempt
    }
}

/// A response with the transport facts consumers need.
package struct Received<Value: Sendable>: Sendable {
    /// Decoded value.
    package let value: Value
    /// When the response finished arriving (observation windows, backbone 2.3).
    package let receivedAt: ContinuousClock.Instant
    /// The response's `Date` header (homeserver clock): converts `Retry-After` dates and is the source of
    /// `ServerInstant` for persisted deadlines (backbone 3.7).
    package let serverDate: Knowledge<ServerInstant>
    /// This request's correlation ID.
    package let trace: RequestTrace

    /// A received `value`.
    package init(
        value: Value, receivedAt: ContinuousClock.Instant, serverDate: Knowledge<ServerInstant>, trace: RequestTrace
    ) {
        self.value = value
        self.receivedAt = receivedAt
        self.serverDate = serverDate
        self.trace = trace
    }
}

/// The coordinator's interface (declared in FabricAPI, implemented by FabricNet).
package protocol RequestSender: Sendable {
    /// Sends one request once. Side effects reach this only from intent steps, `/sync`, login before a
    /// store exists, and logout journal steps (backbone 4.1).
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions)
        async throws(NetworkFailure) -> Received<E.Response>
    /// Sends a read with single flight, negative caching and optional coordinator retries. Only
    /// `ReadEndpoint`s compile here, so a side effect can never be deduplicated or silently retried.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions)
        async throws(NetworkFailure) -> Received<E.Response>
}

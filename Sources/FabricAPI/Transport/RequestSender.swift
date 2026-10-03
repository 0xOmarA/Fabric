package import FabricCore

/// Whose credentials and base URL a request uses.
package enum RequestScope: Sendable, Hashable {
    /// A signed-in account.
    case account(AccountKey)
    /// Before an account exists: discovery, login, registration, OAuth registration and token exchange.
    case anonymous(HomeserverURL)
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

    /// Options for one request.
    package init(
        priority: RequestPriority = .userInitiated, dependency: RemoteDependency = .homeserverOnly,
        whenOffline: OfflineBehavior = .waitForPath, trace: TraceID
    ) {
        self.priority = priority
        self.dependency = dependency
        self.whenOffline = whenOffline
        self.trace = trace
    }
}

/// Whether the coordinator retries a read itself.
package enum CoordinatorRetry: Sendable, Hashable {
    /// Return the first failure; the caller decides.
    case callerOwned
    /// Retry under the central policy with this profile until success, a non-retryable class, or
    /// cancellation.
    case retryRead(RetryProfile)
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

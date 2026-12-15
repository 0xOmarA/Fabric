internal import FabricAPI
internal import FabricCore
internal import FabricProtocol

/// Work the repository's `run()` loop executes as a child task: every fetch, decode and timer, because no
/// package may start a task of its own (BB 6.4).
enum RepositoryJob: Sendable {
    /// Find or download the bytes of a resource.
    case fetch(FetchOrder)
    /// Decode cached bytes at one size.
    case decode(DecodeOrder)
    /// Run a resource again when its retry time comes (awake clock).
    case wake(MediaResourceKey, at: ClockReading, token: FetchToken)
    /// Cancel a fetch whose interest stayed at zero for the linger time (continuous clock).
    case linger(MediaResourceKey, token: FetchToken)
}

/// One fetch the loop runs.
struct FetchOrder: Sendable {
    /// The resource.
    let key: MediaResourceKey
    /// The fetch's token.
    let token: FetchToken
    /// Trips when nobody wants the bytes any more.
    let cancellation: CancellationSwitch
    /// Follows an automatic download through to the network queue.
    let opening: DownloadOpening?
    /// Whether the network may be used.
    let permission: NetworkPermission
    /// The cache pool of the bytes.
    let pool: CachePool
    /// The priority of the download.
    let priority: RequestPriority
    /// The endpoint family to download from.
    let generation: MediaEndpointGeneration
    /// How many bytes the download may write (`ReceivedMediaBounds`).
    let bound: DownloadBound
}

/// One decode the loop runs.
struct DecodeOrder: Sendable {
    /// The cached bytes.
    let media: CachedMedia
    /// The decode requested by the subscriber.
    let target: MediaTarget
    /// The display size.
    let pixels: TargetPixels
    /// The role, which picks the memory pool.
    let role: MediaRole
    /// The decode gate priority.
    let priority: RequestPriority
    /// The decode's token.
    let token: FetchToken
}

/// What a fetch produced.
enum FetchOutcome: Sendable {
    /// The bytes are cached.
    case cached(CachedMedia)
    /// Nobody wants them any more, or the loop stopped.
    case cancelled
    /// The demand forbids a download; the resource waits for the user.
    case awaitingUser(DeclaredByteCount)
    /// The hourly attempt budget is spent until this instant.
    case deferred(ClockReading)
    /// The download failed.
    case network(NetworkFailure)
    /// A local step failed.
    case failed(MediaFailure)
}

/// What a decode produced.
enum DecodeOutcome: Sendable {
    /// Decoded.
    case ready(DecodedMediaRef)
    /// The loop stopped.
    case cancelled
    /// The decode failed.
    case failed(MediaFailure)
}

/// Whether a network attempt may start.
enum AttemptGrant: Sendable {
    /// Yes; it was counted.
    case granted
    /// Not before this instant.
    case deferred(ClockReading)
    /// The fetch is no longer current.
    case stale
    /// Nobody who wants it may fetch it without the person now (the limit fell, or the subscription that might
    /// left): it waits for the person, with this declared size.
    case awaitingUser(DeclaredByteCount)
}

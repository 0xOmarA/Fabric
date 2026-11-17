internal import FabricAPI
internal import FabricCore
internal import FabricProtocol

/// Everything the repository knows about one resource: one fetch state machine shared by every view of it
/// (ES 1.5.2).
struct FetchRecord {
    /// Where the bytes are.
    var phase: FetchPhase = .idle
    /// The decodes of the targets views asked for.
    var targets: [MediaTarget: TargetPhase] = [:]
    /// The live subscriptions.
    var subscribers: [SubscriptionID: Subscriber] = [:]
    /// Network attempts in the last hour.
    var budget = AttemptBudget()
    /// Whether the user asked for the bytes.
    var approval = UserApproval.notGiven
    /// The pending cancellation after interest dropped to zero, if any.
    var linger: Linger = .none
    /// The token of the armed retry timer, so a stale timer does nothing.
    var retryToken: FetchToken?

    /// The number of live subscriptions (interest is counted per consumer, ES 1.5.2).
    var interest: Int {
        subscribers.count
    }

    /// The highest priority any live subscription asks for.
    var priority: RequestPriority {
        subscribers.values.map(\.request.priority).max() ?? .prefetch
    }

    /// The pool the bytes belong in: the role of the first subscriber that asked for this resource.
    var role: MediaRole {
        subscribers.values.min { $0.order < $1.order }?.request.role ?? .content
    }

    /// The most permissive demand among the subscriptions: one view allowed to download is enough.
    var demand: MediaDemand {
        subscribers.values.map(\.request.demand).max { $0.permissiveness < $1.permissiveness } ?? .automatic
    }

    /// How many bytes a download may write: the widest bound of the live subscriptions' demands (`ReceivedMediaBounds`).
    /// The user's approval lifts the automatic limit, never this bound.
    var downloadBound: DownloadBound {
        ReceivedMediaBounds.bound(for: subscribers.values.map(\.request.demand))
    }

    /// Whether the network may be used now, given the demand and the user's approval.
    var networkPermission: NetworkPermission {
        switch (approval, demand) {
        case (.given, _), (.notGiven, .automatic):
            return .allowed
        case (.notGiven, .automaticUpTo(let limit, let declared)):
            guard case .valid(let size) = declared, size <= limit else {
                return .awaitingUser(declared)
            }
            return .allowed
        case (.notGiven, .userAction(let declared)):
            return .awaitingUser(declared)
        }
    }

    /// The state a subscriber with `target` sees.
    func state(for target: MediaTarget) -> MediaFetchState {
        switch phase {
        case .idle:
            return interest > 0 ? .queued(priority) : .idle
        case .deferred:
            return .queued(priority)
        case .running(let running):
            switch running.stage {
            case .queued(let priority): return .queued(priority)
            case .downloading(let transfer): return .downloading(transfer)
            case .verifying: return .verifying
            }
        case .failed(let failure, let retry):
            return .failed(failure, retry)
        case .cached:
            switch targets[target] ?? .pending {
            case .pending, .decoding: return .decoding
            case .ready(let decoded): return .ready(decoded)
            case .failed(let failure, let retry): return .failed(failure, retry)
            }
        }
    }
}

/// Where a resource's bytes are.
enum FetchPhase {
    /// Nothing is happening: no interest yet, or a fetch was cancelled.
    case idle
    /// A fetch is running.
    case running(RunningFetch)
    /// The bytes are in the disk cache.
    case cached(CachedMedia)
    /// The last fetch failed.
    case failed(MediaFailure, MediaRetry)
    /// The hourly attempt budget is spent until this instant; the views see the fetch as queued.
    case deferred(ClockReading)
}

/// A running fetch.
struct RunningFetch {
    /// Its token; results of an older fetch are ignored.
    let token: FetchToken
    /// Trips to cancel it.
    let cancellation: CancellationSwitch
    /// How far it got.
    var stage: FetchStage
}

/// How far a running fetch got.
enum FetchStage: Equatable {
    /// Waiting to start.
    case queued(RequestPriority)
    /// Bytes arriving.
    case downloading(TransferID)
    /// Hash check.
    case verifying
}

/// The decode of one target.
enum TargetPhase {
    /// Not started.
    case pending
    /// Running.
    case decoding(FetchToken)
    /// Done.
    case ready(DecodedMediaRef)
    /// Failed.
    case failed(MediaFailure, MediaRetry)
}

/// One live subscription.
struct Subscriber {
    /// What it asked for.
    let request: MediaRequest
    /// Which view it belongs to.
    let consumer: MediaConsumer
    /// Receives its states.
    let continuation: TrackedStream<MediaFetchState>.Continuation
    /// Arrival order among the record's subscribers.
    let order: UInt64
}

/// Whether the user asked for a resource's bytes.
enum UserApproval: Equatable {
    /// Not yet; the demand rules.
    case notGiven
    /// Yes; download regardless of the automatic limits.
    case given
}

/// Whether a fetch may download.
enum NetworkPermission: Equatable {
    /// Yes.
    case allowed
    /// No; the resource waits for the user. The declared size is shown with the affordance.
    case awaitingUser(DeclaredByteCount)
}

/// A pending cancellation of a fetch nobody wants any more.
enum Linger: Equatable {
    /// None.
    case none
    /// Armed under this token.
    case armed(FetchToken)
}

/// A number that identifies one fetch, decode or timer of the repository.
struct FetchToken: Hashable {
    /// The value.
    let value: UInt64
}

/// The identity of one subscription.
package struct SubscriptionID: Sendable, Hashable {
    /// The value.
    let value: UInt64
}

extension MediaDemand {
    /// What the demand allows, for the log: no content, only the limit.
    var limitDescription: String {
        switch self {
        case .automatic: "fetched without asking"
        case .automaticUpTo(let limit, _): "limit \(limit.value) bytes"
        case .userAction: "only when the person asks"
        }
    }

    /// How much a demand allows without the user: always, up to a limit, never.
    fileprivate var permissiveness: Int {
        switch self {
        case .userAction: 0
        case .automaticUpTo: 1
        case .automatic: 2
        }
    }
}

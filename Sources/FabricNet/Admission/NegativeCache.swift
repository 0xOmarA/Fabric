package import FabricAPI
import FabricCore

/// Remembered failures of keyed reads (ES 1.3.5, backbone 4.6, C51, C75).
///
/// A read that asks for `NegativeCaching.key(k)` and fails with a definitive rejection (404, 403,
/// `M_NOT_FOUND`, `M_FORBIDDEN`, `M_TOO_LARGE`), a server error or a protocol violation is answered with the
/// same failure, without a request, until its backoff ends: 1 minute, doubling with each failure of the key
/// up to 6 hours. Connectivity, rate limits, authentication and cancellations are never cached, because they
/// say nothing about the resource. A success forgets the key. At most 4,096 keys are held, the least recently
/// used leaving first; nothing is persisted, so a restart is a fresh start. A network epoch drops the server
/// errors, so images that failed on a dead network re-arm on wake (MEDIA-03).
struct NegativeCache: Sendable {
    /// Entries by key; every change goes through `changeEntries`, which keeps the census count equal to its size.
    private var entries: [NegativeCacheKey: NegativeEntry] = [:]
    /// The use counter that orders entries for eviction.
    private var useCounter = 0
    /// The keys held, in the composition's census (`net.negativeCache`, backbone 6.4).
    private let held: LiveCounter

    /// An empty cache counting its keys in `census`.
    init(census: ResourceCensus = .standalone()) {
        held = census.counter(CensusName("net.negativeCache"))
    }

    /// The most keys held.
    static let capacity = 4_096
    /// The first backoff.
    static let initialBackoff: Duration = .seconds(60)
    /// The longest backoff.
    static let maximumBackoff: Duration = .seconds(21_600)

    /// The remembered failure of `key` if its backoff has not ended at `now`.
    mutating func cachedFailure(for key: NegativeCacheKey, now: ClockReading) -> NetworkFailure? {
        guard var entry = entries[key], now < entry.until else {
            return nil
        }
        useCounter += 1
        entry.lastUse = useCounter
        changeEntries { $0[key] = entry }
        return entry.failure
    }

    /// Records the outcome of a read of `key` that reached the network at `now`.
    mutating func record(_ outcome: NegativeOutcome, for key: NegativeCacheKey, now: ClockReading) {
        switch outcome {
        case .succeeded:
            changeEntries { $0[key] = nil }
        case .failed(let failure):
            guard Self.isCacheable(failure) else {
                return
            }
            let backoff = entries[key].map { min($0.backoff * 2, Self.maximumBackoff) } ?? Self.initialBackoff
            useCounter += 1
            let entry = NegativeEntry(failure: failure, until: now.advanced(by: backoff), backoff: backoff, lastUse: useCounter)
            changeEntries { $0[key] = entry }
            evictIfFull()
        }
    }

    /// A network epoch: server errors are forgotten, definitive rejections stay.
    mutating func networkEpochAdvanced() {
        changeEntries { entries in
            entries = entries.filter { _, entry in
                if case .serverUnavailable = entry.failure {
                    return false
                }
                return true
            }
        }
    }

    /// Applies `change` to the entries and moves the census count with their number.
    private mutating func changeEntries(_ change: (inout [NegativeCacheKey: NegativeEntry]) -> Void) {
        let before = entries.count
        change(&entries)
        held.moved(from: before, to: entries.count)
    }

    /// The number of keys held.
    var count: Int { entries.count }

    /// Whether `failure` may be cached (ES 1.3.5).
    static func isCacheable(_ failure: NetworkFailure) -> Bool {
        switch failure {
        case .rejected(let kind, let status):
            switch kind {
            case .notFound, .forbidden, .tooLarge: true
            default: status == 403 || status == 404
            }
        case .serverUnavailable, .protocolViolation:
            true
        case .connectivity, .outcomeUnknown, .rateLimited, .authentication, .interactiveAuthRequired, .cancelled,
            .localFault:
            false
        }
    }

    /// Drops the least recently used entry when over capacity.
    private mutating func evictIfFull() {
        guard entries.count > Self.capacity,
            let oldest = entries.min(by: { $0.value.lastUse < $1.value.lastUse })?.key
        else {
            return
        }
        changeEntries { $0[oldest] = nil }
    }
}

/// What a keyed read that reached the network produced.
enum NegativeOutcome: Sendable {
    /// It succeeded.
    case succeeded
    /// It failed with this classification.
    case failed(NetworkFailure)
}

/// One remembered failure.
private struct NegativeEntry: Sendable {
    /// The failure answered meanwhile.
    let failure: NetworkFailure
    /// When the next request may go.
    let until: ClockReading
    /// The backoff that produced `until`; the next failure doubles it.
    let backoff: Duration
    /// When the entry was last written or answered, for eviction.
    var lastUse: Int
}

import FabricAPI
import FabricCore

/// The fixed facts of an exchange.
struct ExchangeFacts: Sendable {
    /// Whose request it is.
    let scope: RequestScope
    /// The endpoint's operation.
    let operation: OperationID
    /// Its pool.
    let rateClass: RateClass
    /// What repeating it does.
    let effect: EffectClass
    /// Its deadlines.
    let profile: TimeoutProfile
    /// The epoch it was issued in.
    let epoch: NetworkEpoch
    /// The caller's trace with the attempt number.
    let trace: RequestTrace
    /// The transfer it reports progress for, if it is one.
    let transfer: TransferTarget?
    /// How the request that started it passed its remote server's breaker; the exchange's one recorded
    /// outcome goes to that breaker with this pass, whoever of the joined callers records it.
    let breaker: BreakerClearance
    /// The most its answer may hold and the longest it may take (`ResponseBounds`).
    let bound: ResponseBound
}

/// The transfer an exchange moves.
struct TransferTarget: Sendable {
    /// The board key.
    let id: TransferID
    /// The size when known.
    let expected: Knowledge<Int64>
    /// Bytes an earlier exchange already moved: a resumed download continues counting from them.
    let alreadyCompleted: Int64
    /// For an automatic download that can be opened while it waits.
    let opening: DownloadOpening?

    /// A transfer of `id` expecting `expected` bytes, of which `alreadyCompleted` are already in place.
    init(id: TransferID, expected: Knowledge<Int64>, alreadyCompleted: Int64 = 0, opening: DownloadOpening? = nil) {
        self.id = id
        self.expected = expected
        self.alreadyCompleted = alreadyCompleted
        self.opening = opening
    }
}

/// What one caller of an exchange receives: the outcome, and whether this caller is the one that applies it.
struct CallerOutcome: Sendable {
    /// The exchange's outcome, or `.cancelledByFabric(.caller)` for a caller that detached.
    let outcome: TransportOutcome
    /// Whether this caller feeds the outcome to connectivity, breakers, the negative cache and pauses.
    let duty: OutcomeDuty
}

/// Whether a caller applies its exchange's outcome to the admission state (ES 1.3.5).
///
/// Single flight joins many callers to one wire exchange, and the exchange is one piece of evidence: three
/// callers of one 503 are one failure for the breaker, one backoff step for the negative cache and one
/// connectivity failure. Exactly one caller that receives the settled outcome records it; a caller that
/// detached first has seen no outcome and records nothing.
enum OutcomeDuty: Sendable, Equatable {
    /// This caller records the outcome's effects and logs its request.
    case records
    /// This caller only logs its request.
    case logsOnly
}

/// Why Fabric cancels an exchange.
enum ExchangeCancellation: Sendable, Equatable {
    /// Its last caller left.
    case caller
    /// A network epoch (ES 1.3.7).
    case epoch
    /// An ownership yield (backbone 3.3).
    case yield
    /// Its first-byte, idle or total deadline passed.
    case deadline
    /// Its body passed this many bytes, its bound (`ResponseBounds`).
    case tooLarge(limit: Int)
}

/// A snapshot of an exchange's activity.
struct ExchangeActivity: Sendable, Equatable {
    /// When it started.
    let startedAt: ClockReading
    /// When request body bytes last went out.
    let lastSentAt: ClockReading?
    /// When the first response byte arrived.
    let firstByteAt: ClockReading?
    /// When the last response byte arrived.
    let lastByteAt: ClockReading?
    /// Response body bytes so far.
    let receivedBytes: Int
    /// Whether the transport completed it.
    let progress: ExchangeProgress

    /// What changes whenever bytes move in either direction.
    var progressMarker: ProgressMarker {
        ProgressMarker(lastSentAt: lastSentAt, lastByteAt: lastByteAt, receivedBytes: receivedBytes)
    }
}

/// Whether the transport has completed an exchange, so the deadline watcher knows when to stop.
enum ExchangeProgress: Sendable, Equatable {
    /// The transport has not reported a completion yet; deadlines still apply.
    case running
    /// The transport reported its completion (a response, a failure or a cancellation).
    case completed
}

/// The parts of an activity snapshot that move with bytes.
struct ProgressMarker: Sendable, Equatable {
    /// Last sent byte.
    let lastSentAt: ClockReading?
    /// Last received byte.
    let lastByteAt: ClockReading?
    /// Received count.
    let receivedBytes: Int
}

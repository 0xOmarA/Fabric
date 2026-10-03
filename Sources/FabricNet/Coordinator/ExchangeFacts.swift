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
}

/// The transfer an exchange moves.
struct TransferTarget: Sendable {
    /// The board key.
    let id: TransferID
    /// The size when known.
    let expected: Knowledge<Int64>
}

/// Why Fabric cancels an exchange.
enum ExchangeCancellation: Sendable, Equatable {
    /// Its last caller left.
    case caller
    /// A network epoch (ES 1.3.7).
    case epoch
    /// An ownership yield (backbone 3.3).
    case yield
    /// Its first-byte or idle deadline passed.
    case deadline
}

/// A snapshot of an exchange's activity.
struct ExchangeActivity: Sendable, Equatable {
    /// When it started.
    let startedAt: NetInstant
    /// When request body bytes last went out.
    let lastSentAt: NetInstant?
    /// When the first response byte arrived.
    let firstByteAt: NetInstant?
    /// When the last response byte arrived.
    let lastByteAt: NetInstant?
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
    let lastSentAt: NetInstant?
    /// Last received byte.
    let lastByteAt: NetInstant?
    /// Received count.
    let receivedBytes: Int
}

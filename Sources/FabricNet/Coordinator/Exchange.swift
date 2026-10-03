import FabricAPI
import FabricCore
internal import Synchronization

/// One HTTP exchange on the wire, shared by every caller that single flight joined to it (ES 1.3.5).
///
/// The exchange outlives any one caller: each caller attaches, waits and may detach; the exchange is
/// cancelled only when its last caller detaches, by a network epoch or a yield while it has no response
/// byte, or by its own first-byte or idle deadline. It records when bytes arrive, which is all the deadline
/// watch and the epoch rule need, and reports counts to the progress board. When the transport completes it,
/// `settled` runs once, from whatever thread completed it, to return the slot and leave the in-flight table.
final class Exchange: TransportObserver, Sendable {
    /// The identity in the in-flight table.
    let id: Int
    /// What the exchange is and where it belongs.
    let facts: ExchangeFacts
    /// The coordinator's clock.
    private let clock: NetClock
    /// Where byte counts go.
    private let board: TransferProgressBoard
    /// Runs once when the transport completes.
    private let settled: @Sendable (Exchange) -> Void
    /// The mutable part.
    private let state: Mutex<ExchangeState>

    /// An exchange starting now.
    init(
        id: Int, facts: ExchangeFacts, clock: NetClock, board: TransferProgressBoard,
        settled: @escaping @Sendable (Exchange) -> Void
    ) {
        self.id = id
        self.facts = facts
        self.clock = clock
        self.board = board
        self.settled = settled
        state = Mutex(ExchangeState(startedAt: clock.now))
    }

    /// Stores the transport's handle; cancels at once when a cancellation came first.
    func begin(_ handle: any TransportHandle) {
        let cancelNow = state.withLock { state -> Bool in
            guard state.outcome == nil else {
                return false
            }
            state.handle = handle
            return state.cancellation != nil
        }
        if cancelNow {
            handle.cancel()
        }
    }

    /// A new caller; its ticket names it in `outcome` and `detach`.
    func attach() -> Int {
        state.withLock { state in
            state.nextTicket += 1
            state.attached.insert(state.nextTicket)
            return state.nextTicket
        }
    }

    /// Waits for the outcome; the caller's cancellation detaches it and answers `.cancelledByFabric(.caller)`.
    func outcome(for ticket: Int) async -> TransportOutcome {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<TransportOutcome, Never>) in
                let immediate = state.withLock { state -> TransportOutcome? in
                    if let outcome = state.outcome {
                        return outcome
                    }
                    guard state.attached.contains(ticket) else {
                        return .cancelledByFabric(.caller)
                    }
                    state.waiters[ticket] = continuation
                    return nil
                }
                if let immediate {
                    continuation.resume(returning: immediate)
                }
            }
        } onCancel: {
            detach(ticket)
        }
    }

    /// A caller leaves; the last one to leave cancels the exchange.
    func detach(_ ticket: Int) {
        let effects = state.withLock { state -> DetachEffects in
            let waiter = state.waiters.removeValue(forKey: ticket)
            state.attached.remove(ticket)
            guard state.attached.isEmpty, state.outcome == nil, state.cancellation == nil else {
                return DetachEffects(waiter: waiter, handle: nil)
            }
            state.cancellation = .caller
            return DetachEffects(waiter: waiter, handle: state.handle)
        }
        effects.waiter?.resume(returning: .cancelledByFabric(.caller))
        effects.handle?.cancel()
    }

    /// Cancels the exchange for `reason` unless it already ended or is being cancelled.
    @discardableResult
    func cancel(_ reason: ExchangeCancellation) -> Bool {
        let handle = state.withLock { state -> CancelDecision in
            guard state.outcome == nil, state.cancellation == nil else {
                return .alreadyEnding
            }
            state.cancellation = reason
            return .cancel(state.handle)
        }
        switch handle {
        case .alreadyEnding:
            return false
        case .cancel(let handle):
            handle?.cancel()
            return true
        }
    }

    /// What the exchange has received so far.
    var activity: ExchangeActivity {
        state.withLock { state in
            ExchangeActivity(
                startedAt: state.startedAt, lastSentAt: state.lastSentAt, firstByteAt: state.firstByteAt,
                lastByteAt: state.lastByteAt, receivedBytes: state.receivedBytes, ended: state.outcome != nil)
        }
    }

    /// Runs the first-byte and idle deadlines of the exchange's profile until it ends (ES 1.2.1, E10):
    /// before the first response byte the first-byte deadline counts from the start or the last sent byte,
    /// after it the idle deadline counts from the last byte. A deadline that passes with no new activity
    /// cancels the exchange, which then fails as a timeout.
    func watchDeadlines() async {
        while true {
            let snapshot = activity
            guard !snapshot.ended else {
                return
            }
            let deadline = deadline(after: snapshot)
            do {
                try await clock.sleep(until: deadline)
            } catch {
                return
            }
            let now = activity
            if !now.ended, now.progressMarker == snapshot.progressMarker, clock.now >= deadline {
                cancel(.deadline)
            }
        }
    }

    /// The instant the current deadline passes.
    private func deadline(after activity: ExchangeActivity) -> NetInstant {
        switch activity.lastByteAt {
        case .some(let last):
            return last.advanced(by: facts.profile.idleDeadline)
        case .none:
            let anchor = max(activity.startedAt, activity.lastSentAt ?? activity.startedAt)
            return anchor.advanced(by: facts.profile.firstByteDeadline)
        }
    }

    /// The head arrived: the first response byte.
    func transportReceivedHead() {
        let now = clock.now
        state.withLock { state in
            state.firstByteAt = state.firstByteAt ?? now
            state.lastByteAt = now
        }
    }

    /// Body bytes arrived.
    func transportReceived(byteCount: Int) {
        let now = clock.now
        let total = state.withLock { state -> Int in
            state.firstByteAt = state.firstByteAt ?? now
            state.lastByteAt = now
            state.receivedBytes += byteCount
            return state.receivedBytes
        }
        board.recordReceived(total, trace: facts.trace, publication: .whenDue)
        facts.transfer.map { transfer in
            board.recordTransfer(
                TransferProgress(completedBytes: Int64(total), totalBytes: transfer.expected), of: transfer.id,
                publication: .whenDue)
        }
    }

    /// Request body bytes went out (uploads).
    func transportSent(totalBytes: Int64) {
        let now = clock.now
        state.withLock { $0.lastSentAt = now }
        facts.transfer.map { transfer in
            board.recordTransfer(
                TransferProgress(completedBytes: totalBytes, totalBytes: transfer.expected), of: transfer.id,
                publication: .whenDue)
        }
    }

    /// The transport completed the exchange.
    func transportFinished(_ completion: TransportCompletion) {
        let settlement = state.withLock { state -> Settlement? in
            guard state.outcome == nil else {
                return nil
            }
            let outcome = Self.outcome(of: completion, cancellation: state.cancellation)
            state.outcome = outcome
            state.handle = nil
            let waiters = Array(state.waiters.values)
            state.waiters = [:]
            return Settlement(outcome: outcome, waiters: waiters, receivedBytes: state.receivedBytes)
        }
        guard let settlement else {
            return
        }
        board.recordReceived(settlement.receivedBytes, trace: facts.trace, publication: .final)
        board.endReceived(trace: facts.trace.id)
        settled(self)
        settlement.waiters.forEach { $0.resume(returning: settlement.outcome) }
    }

    /// The outcome a completion stands for, given why Fabric cancelled the exchange, if it did.
    private static func outcome(of completion: TransportCompletion, cancellation: ExchangeCancellation?)
        -> TransportOutcome
    {
        switch (completion, cancellation) {
        case (.response(let response), _): .response(response)
        case (.failed(let code, let start), _): .transportError(code, start)
        case (.cancelled(let start), .deadline): .transportError(.timedOut, start)
        case (.cancelled, .epoch): .cancelledByFabric(.networkEpoch)
        case (.cancelled, .yield): .cancelledByFabric(.yield)
        case (.cancelled, .caller), (.cancelled, .none): .cancelledByFabric(.caller)
        }
    }
}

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
    let ended: Bool

    /// What changes whenever bytes move in either direction.
    var progressMarker: ProgressMarker {
        ProgressMarker(lastSentAt: lastSentAt, lastByteAt: lastByteAt, receivedBytes: receivedBytes)
    }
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

/// The mutable state of an exchange.
private struct ExchangeState {
    /// When it started.
    let startedAt: NetInstant
    /// The transport's handle while running.
    var handle: (any TransportHandle)?
    /// Attached callers.
    var attached: Set<Int> = []
    /// Callers waiting for the outcome.
    var waiters: [Int: CheckedContinuation<TransportOutcome, Never>] = [:]
    /// The last ticket issued.
    var nextTicket = 0
    /// Why Fabric is cancelling it, once decided.
    var cancellation: ExchangeCancellation?
    /// The outcome, once completed.
    var outcome: TransportOutcome?
    /// When request bytes last went out.
    var lastSentAt: NetInstant?
    /// When the first response byte arrived.
    var firstByteAt: NetInstant?
    /// When the last response byte arrived.
    var lastByteAt: NetInstant?
    /// Response body bytes so far.
    var receivedBytes = 0

    /// A state starting at `startedAt`.
    init(startedAt: NetInstant) {
        self.startedAt = startedAt
    }
}

/// What a detach must do outside the lock.
private struct DetachEffects {
    /// The caller's continuation to answer.
    let waiter: CheckedContinuation<TransportOutcome, Never>?
    /// The handle to cancel when the last caller left.
    let handle: (any TransportHandle)?
}

/// Whether a cancellation proceeds.
private enum CancelDecision {
    /// The exchange already ended or is being cancelled.
    case alreadyEnding
    /// Cancel the handle (absent until the transport returned it).
    case cancel((any TransportHandle)?)
}

/// What completion hands out.
private struct Settlement {
    /// The outcome.
    let outcome: TransportOutcome
    /// The callers to resume.
    let waiters: [CheckedContinuation<TransportOutcome, Never>]
    /// The final received count.
    let receivedBytes: Int
}

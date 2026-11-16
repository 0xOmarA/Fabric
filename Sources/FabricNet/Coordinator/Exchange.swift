import FabricAPI
import FabricCore
internal import Synchronization

/// One HTTP exchange on the wire, shared by every caller that single flight joined to it (ES 1.3.5).
///
/// The exchange outlives any one caller: each caller attaches, waits and may detach; the exchange is
/// cancelled only when its last caller detaches, by a network epoch or a yield while it has no response
/// byte, or by its own first-byte or idle deadline. Once its cancellation is decided it takes no new caller,
/// so a read arriving in that window starts an exchange of its own instead of inheriting a cancellation it
/// never asked for. It records when bytes arrive, which is all the deadline watch and the epoch rule need,
/// and reports counts to the progress board. When the transport completes it, `settled` runs once, from
/// whatever thread completed it, to return the slot and leave the in-flight table; the first caller to
/// receive the settled outcome is the one that records its effects (`OutcomeDuty`). Its waiting callers count
/// busy before `settled` runs and resume after it (backbone 3.7): a resumed caller never finds its exchange
/// still in flight, and a manual host's `settle`, which waits for the in-flight count to fall, never sees it
/// fall while a caller that has the response is still parked.
final class Exchange: TransportObserver, Sendable {
    /// The identity in the in-flight table.
    let id: Int
    /// What the exchange is and where it belongs.
    let facts: ExchangeFacts
    /// The coordinator's clock.
    private let clock: OpenedClock
    /// Where byte counts go.
    private let board: TransferProgressBoard
    /// Runs once when the transport completes.
    private let settled: @Sendable (Exchange) -> Void
    /// The mutable part.
    private let state: Mutex<ExchangeState>

    /// An exchange starting now.
    init(
        id: Int, facts: ExchangeFacts, clock: OpenedClock, board: TransferProgressBoard,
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
        if let transfer = facts.transfer {
            board.follow(transfer.id, expected: transfer.expected) { handle.bodyBytesWritten }
        }
    }

    /// The caller that started the exchange; its ticket names it in `outcome` and `detach`. The starter is
    /// always attached, even when an epoch cancelled the exchange before it got here, so it learns why.
    func attach() -> Int {
        state.withLock { state in state.issueTicket() }
    }

    /// The callers attached now: the starter and every joiner that has not left.
    var attachedCallers: Int {
        state.withLock { $0.attached.count }
    }

    /// A caller joining through single flight, or `nil` when the exchange's cancellation is already decided
    /// (its last caller left, an epoch, a yield or a deadline) or the transport completed it (it is about to
    /// leave the table), so the caller must start its own exchange.
    func join() -> Int? {
        state.withLock { state in
            guard state.cancellation == nil, state.outcome == nil else {
                return nil
            }
            return state.issueTicket()
        }
    }

    /// Waits for the outcome; the caller's cancellation detaches it and answers `.cancelledByFabric(.caller)`
    /// with nothing to record.
    ///
    /// The wait is an external wait (backbone 3.7, CR-W13-19) on `net.exchange`: the transport completes the exchange
    /// from outside the tracked tasks (a URLSession delegate thread, a test playing the server), so the waiting caller is
    /// idle and listed as waiting on the network, and the completion counts it busy before resuming it. A manual clock's
    /// `advance` and `settle` therefore return while a request is on the wire.
    func outcome(for ticket: Int) async -> CallerOutcome {
        await withTaskCancellationHandler {
            await ExternalWait.wait(on: Self.waitSource) { (resumer: TrackedResumer<CallerOutcome, Never>) in
                let immediate = state.withLock { state -> CallerOutcome? in
                    if let outcome = state.outcome {
                        return CallerOutcome(outcome: outcome, duty: state.claimDuty())
                    }
                    guard state.attached.contains(ticket) else {
                        return CallerOutcome(outcome: .cancelledByFabric(.caller), duty: .logsOnly)
                    }
                    state.waiters[ticket] = resumer
                    return nil
                }
                if let immediate {
                    resumer.resume(returning: immediate)
                }
            }
        } onCancel: {
            detach(ticket)
        }
    }

    /// The source an outcome wait is listed under in an activity snapshot's `external`.
    static let waitSource = "net.exchange"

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
        effects.waiter?.resume(returning: CallerOutcome(outcome: .cancelledByFabric(.caller), duty: .logsOnly))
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
                lastByteAt: state.lastByteAt, receivedBytes: state.receivedBytes,
                progress: state.outcome == nil ? .running : .completed)
        }
    }

    /// Runs the first-byte and idle deadlines of the exchange's profile until it ends (ES 1.2.1, E10):
    /// before the first response byte the first-byte deadline counts from the start or the last sent byte,
    /// after it the idle deadline counts from the last byte; neither passes the total bound from the start
    /// (`ResponseBounds`). A deadline that passes with no new activity cancels the exchange, and the total bound
    /// cancels it whatever arrived; it then fails as a timeout.
    func watchDeadlines() async {
        while true {
            let snapshot = activity
            guard case .running = snapshot.progress else {
                return
            }
            let deadline = deadline(after: snapshot)
            do {
                try await clock.sleep(until: deadline)
            } catch {
                return
            }
            let now = activity
            let pastTotal = clock.now >= now.startedAt.advanced(by: facts.bound.total)
            if case .running = now.progress, now.progressMarker == snapshot.progressMarker || pastTotal, clock.now >= deadline {
                cancel(.deadline)
                return
            }
        }
    }

    /// The instant the current deadline passes: the first-byte or idle deadline, never later than the total bound from
    /// the start (`ResponseBounds`), so bytes trickled just inside the idle deadline cannot hold the exchange open.
    private func deadline(after activity: ExchangeActivity) -> ClockReading {
        let total = activity.startedAt.advanced(by: facts.bound.total)
        switch activity.lastByteAt {
        case .some(let last):
            return min(last.advanced(by: facts.profile.idleDeadline), total)
        case .none:
            let anchor = max(activity.startedAt, activity.lastSentAt ?? activity.startedAt)
            return min(anchor.advanced(by: facts.profile.firstByteDeadline), total)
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

    /// Whether Fabric decided to cancel the exchange.
    var cancelling: Bool {
        state.withLock { $0.cancellation != nil }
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
        if total > facts.bound.bytes {
            cancel(.tooLarge(limit: facts.bound.bytes))
        }
        board.recordReceived(total, trace: facts.trace, publication: .whenDue)
        facts.transfer.map { transfer in
            board.recordTransfer(
                TransferProgress(completedBytes: transfer.alreadyCompleted + Int64(total), totalBytes: transfer.expected),
                of: transfer.id, publication: .whenDue)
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
            let waiters = state.waiters.values.map { waiter in
                SettledWaiter(resumer: waiter, outcome: CallerOutcome(outcome: outcome, duty: state.claimDuty()))
            }
            state.waiters = [:]
            return Settlement(waiters: waiters, receivedBytes: state.receivedBytes)
        }
        guard let settlement else {
            return
        }
        // A request that ended without a body byte publishes no final total: a 0 would reach the sync engine as received
        // bytes, which the watchdog counts as progress (backbone 6.4), so a silent long poll restarted by it never stalled.
        if settlement.receivedBytes > 0 {
            board.recordReceived(settlement.receivedBytes, trace: facts.trace, publication: .final)
        }
        board.endReceived(trace: facts.trace.id)
        let resumptions = settlement.waiters.map { $0.resumer.claim(returning: $0.outcome) }
        settled(self)
        resumptions.forEach { $0.run() }
    }

    /// The outcome a completion stands for, given why Fabric cancelled the exchange, if it did.
    private static func outcome(of completion: TransportCompletion, cancellation: ExchangeCancellation?)
        -> TransportOutcome
    {
        switch (completion, cancellation) {
        case (.response, .tooLarge(let limit)), (.failed, .tooLarge(let limit)):
            // The body passed its bound: whatever the transport did after the cancellation, the answer is dropped.
            .transportError(.responseTooLarge(limit: limit), .started)
        case (.response(let response), _): .response(response)
        case (.failed(let code, let start), _): .transportError(code, start)
        case (.cancelled(let start), .deadline): .transportError(.timedOut, start)
        case (.cancelled(let start), .tooLarge(let limit)): .transportError(.responseTooLarge(limit: limit), start)
        case (.cancelled, .epoch): .cancelledByFabric(.networkEpoch)
        case (.cancelled, .yield): .cancelledByFabric(.yield)
        case (.cancelled, .caller), (.cancelled, .none): .cancelledByFabric(.caller)
        }
    }
}

/// The mutable state of an exchange.
private struct ExchangeState {
    /// When it started.
    let startedAt: ClockReading
    /// The transport's handle while running.
    var handle: (any TransportHandle)?
    /// Attached callers.
    var attached: Set<Int> = []
    /// Callers waiting for the outcome.
    var waiters: [Int: TrackedResumer<CallerOutcome, Never>] = [:]
    /// The last ticket issued.
    var nextTicket = 0
    /// Why Fabric is cancelling it, once decided.
    var cancellation: ExchangeCancellation?
    /// The outcome, once completed.
    var outcome: TransportOutcome?
    /// When request bytes last went out.
    var lastSentAt: ClockReading?
    /// When the first response byte arrived.
    var firstByteAt: ClockReading?
    /// When the last response byte arrived.
    var lastByteAt: ClockReading?
    /// Response body bytes so far.
    var receivedBytes = 0
    /// Whether a caller already took the duty of recording the settled outcome.
    var duty = DutyClaim.unclaimed

    /// A state starting at `startedAt`.
    init(startedAt: ClockReading) {
        self.startedAt = startedAt
    }

    /// Attaches a new caller and returns its ticket.
    mutating func issueTicket() -> Int {
        nextTicket += 1
        attached.insert(nextTicket)
        return nextTicket
    }

    /// The duty of a caller receiving the settled outcome: the first one records, every later one logs.
    mutating func claimDuty() -> OutcomeDuty {
        switch duty {
        case .unclaimed:
            duty = .claimed
            return .records
        case .claimed:
            return .logsOnly
        }
    }
}

/// Whether the settled outcome's recording duty has been handed out.
private enum DutyClaim {
    /// No caller has received the settled outcome yet.
    case unclaimed
    /// One caller received it and records its effects.
    case claimed
}

/// What a detach must do outside the lock.
private struct DetachEffects {
    /// The caller's wait to answer.
    let waiter: TrackedResumer<CallerOutcome, Never>?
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
    /// The callers to resume, each with its duty.
    let waiters: [SettledWaiter]
    /// The final received count.
    let receivedBytes: Int
}

/// A waiting caller and what it receives at settlement.
private struct SettledWaiter {
    /// The caller's wait.
    let resumer: TrackedResumer<CallerOutcome, Never>
    /// The outcome with this caller's duty.
    let outcome: CallerOutcome
}

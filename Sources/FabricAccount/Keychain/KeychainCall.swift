internal import FabricCore
internal import Synchronization

/// One blocking Keychain call and everyone waiting for its answer (EI 1.6: at most one outstanding call per
/// item; later readers await the same result).
///
/// The call runs on its item's `KeychainItemLane` thread and is never cancelled: a caller whose deadline passes
/// stops waiting and reports `interactionRequired`, the call stays outstanding, and its late answer is handed
/// to `lateAnswer` so the accounts waiting for the key retry at once instead of on a timer.
///
/// A waiter's wait for the answer is an `ExternalWait` (backbone 3.7): the lane's thread, not a tracked task, ends it,
/// so a manual clock sees the waiter idle while the call is outstanding and its deadline is a tracked sleep.
final class KeychainCall<Answer: Sendable>: Sendable {
    /// The answer, or the callers waiting for it.
    private let state = Mutex(CallState<Answer>.pending(waiters: [:], nextTicket: 0, overdue: .onTime))
    /// Told about an answer that arrived after some caller's deadline.
    private let lateAnswer: @Sendable () -> Void

    /// A call whose late answer is reported to `lateAnswer`.
    init(lateAnswer: @escaping @Sendable () -> Void) {
        self.lateAnswer = lateAnswer
    }

    /// Whether the call has answered; an answered call is never joined, a new one starts instead.
    var isAnswered: Bool {
        state.withLock { state in
            switch state {
            case .pending: false
            case .answered: true
            }
        }
    }

    /// Delivers the answer to every waiter (on the lane thread).
    func answer(_ answer: Answer) {
        let delivery = state.withLock { state -> AnswerDelivery<Answer> in
            switch state {
            case .answered:
                return AnswerDelivery(waiters: [], overdue: .onTime)
            case .pending(let waiters, _, let overdue):
                state = .answered(answer)
                return AnswerDelivery(waiters: Array(waiters.values), overdue: overdue)
            }
        }
        delivery.waiters.forEach { $0.resume(returning: .answered(answer)) }
        switch delivery.overdue {
        case .onTime: break
        case .overdue: lateAnswer()
        }
    }

    /// Waits for the answer within `limit` of `clock`; past it the call stays outstanding and the wait reports
    /// `.deadlinePassed`. The race runs as tracked children of `activity`.
    func wait(within limit: DeadlineLimit, clock: OpenedClock, activity: Activity) async -> CallWait<Answer> {
        switch limit {
        case .unbounded:
            return await answerOrCancellation()
        case .after(let duration):
            return await withTrackedTaskGroup(in: activity, of: CallWait<Answer>.self) { group in
                group.addTask("keychain.answer") { await self.answerOrCancellation() }
                group.addTask("keychain.deadline") {
                    do throws(CancellationError) {
                        try await clock.sleep(for: duration)
                        return self.overdueOrAnswered()
                    } catch {
                        return .cancelled
                    }
                }
                let first = await group.next() ?? .cancelled
                group.cancelAll()
                return first
            }
        }
    }

    /// The answer, or `.cancelled` when the waiting task is cancelled first.
    private func answerOrCancellation() async -> CallWait<Answer> {
        let grant = state.withLock { state -> TicketGrant<Answer> in
            switch state {
            case .answered(let answer):
                return .alreadyAnswered(answer)
            case .pending(let waiters, let next, let overdue):
                state = .pending(waiters: waiters, nextTicket: next + 1, overdue: overdue)
                return .ticket(next)
            }
        }
        switch grant {
        case .alreadyAnswered(let answer): return .answered(answer)
        case .ticket(let ticket): return await registeredWait(ticket)
        }
    }

    /// Waits under `ticket` until the answer or the task's cancellation, whichever comes first.
    private func registeredWait(_ ticket: Int) async -> CallWait<Answer> {
        await withTaskCancellationHandler {
            await ExternalWait.wait(on: "keychain.lane") { (resumer: TrackedResumer<CallWait<Answer>, Never>) in
                let immediate = state.withLock { state -> CallWait<Answer>? in
                    switch state {
                    case .answered(let answer):
                        return .answered(answer)
                    case .pending(var waiters, let next, let overdue):
                        guard !Task.isCancelled else {
                            return .cancelled
                        }
                        waiters[ticket] = resumer
                        state = .pending(waiters: waiters, nextTicket: next, overdue: overdue)
                        return nil
                    }
                }
                if let immediate {
                    resumer.resume(returning: immediate)
                }
            }
        } onCancel: {
            let removed = state.withLock { state -> TrackedResumer<CallWait<Answer>, Never>? in
                guard case .pending(var waiters, let next, let overdue) = state else {
                    return nil
                }
                let resumer = waiters.removeValue(forKey: ticket)
                state = .pending(waiters: waiters, nextTicket: next, overdue: overdue)
                return resumer
            }
            removed?.resume(returning: .cancelled)
        }
    }

    /// At a caller's deadline: the answer if it has just arrived, otherwise records that a caller gave up so
    /// the answer is announced when it comes. One lock covers both, so no answer slips between them unannounced.
    private func overdueOrAnswered() -> CallWait<Answer> {
        state.withLock { state in
            switch state {
            case .answered(let answer):
                return .answered(answer)
            case .pending(let waiters, let next, _):
                state = .pending(waiters: waiters, nextTicket: next, overdue: .overdue)
                return .deadlinePassed
            }
        }
    }
}

/// How one wait for a Keychain call ended.
enum CallWait<Answer: Sendable>: Sendable {
    /// The call answered.
    case answered(Answer)
    /// The deadline passed; the call is still outstanding.
    case deadlinePassed
    /// The waiting task was cancelled.
    case cancelled
}

/// The state of one call.
private enum CallState<Answer: Sendable> {
    /// Not answered yet: the waiters by ticket, the next ticket, and whether a deadline passed.
    case pending(waiters: [Int: TrackedResumer<CallWait<Answer>, Never>], nextTicket: Int, overdue: Overdue)
    /// Answered.
    case answered(Answer)
}

/// Whether some caller's deadline passed before the answer.
private enum Overdue {
    /// Every waiter so far got or is still within its deadline.
    case onTime
    /// A caller gave up; the answer must be announced.
    case overdue
}

/// What a new waiter gets when it asks for a ticket.
private enum TicketGrant<Answer: Sendable> {
    /// The call had already answered.
    case alreadyAnswered(Answer)
    /// A ticket under which the waiter registers.
    case ticket(Int)
}

/// The waiters to resume once the answer is in.
private struct AnswerDelivery<Answer: Sendable> {
    /// The waits to resume.
    let waiters: [TrackedResumer<CallWait<Answer>, Never>]
    /// Whether to announce the answer as late.
    let overdue: Overdue
}

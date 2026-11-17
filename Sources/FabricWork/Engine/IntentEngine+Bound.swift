internal import FabricCore
internal import FabricStore

/// The connectivity bound (`IntentKind.connectivityBound`, `IntentBoundMark`, DESIGN 3.12.3): a bounded intent that is
/// still unsent once it has waited its bound, after waiting for a connection, is held for the person
/// (`ParkReason.noConnection`) instead of going out by itself. The wait is judged on the machine's continuous clock
/// (`IntentBoundMark.waited(at:bound:)`), never on the homeserver's clock or a wall clock that can be set.
///
/// The engine gates every remote step of a bounded intent that comes out of a wait: its first look in this process
/// (a launch, the lane head ahead of it ending, a Send Now), the path returning, a retry's backoff ending. A step that
/// follows its own intent's progress (`advanced`) passes, so a long upload never holds the message it carries. At the gate
/// the engine reads the mark from the store once (writing one when no row has one yet, and writing it again on this boot's
/// clock when it is of another boot or of version 4), holds the intent once it has waited its bound, and otherwise lets
/// the step start. While the intent waits for the path, a timer on the engine's continuous clock holds it when the rest
/// of its bound has run, so a Mac that stays offline shows the held row an hour after the act.
/// The hold is a write that parks the row only while it is still pending, and no step of the intent starts while a read
/// or a hold of its bound is on its way.
extension IntentEngine {
    /// Whether a remote step of `id`, whose kind's bound is `bound`, may start now. A closed gate with no mark read starts
    /// its read and answers no; a bound waited out starts the hold and answers no; otherwise the gate opens until the step
    /// ends in another wait.
    func boundAdmits(_ id: IntentID, bound: Duration, mailbox: EngineMailbox, group: inout TrackedDiscardingTaskGroup) -> Bool {
        guard var entry = tracking[id]?.bound else {
            return true
        }
        entry.length = bound
        switch entry.work {
        case .checking, .holding:
            return false
        case .timer(let timer):
            timer.cancel()
            entry.work = nil
        case nil:
            break
        }
        tracking[id]?.bound = entry
        if case .open = entry.gate {
            return true
        }
        guard let mark = entry.mark else {
            readBound(id, bound: bound, mailbox: mailbox, group: &group)
            return false
        }
        let wait = mark.waited(at: wallClock.reading(), bound: bound)
        guard wait.waited < bound else {
            holdIntent(id, wait: wait, mailbox: mailbox, group: &group)
            return false
        }
        tracking[id]?.bound.gate = .open
        return true
    }

    /// Notes that `id`, whose kind's bound is `bound`, waits for the path: its gate closes, and a timer holds it after the
    /// rest of its bound unless the path returns first (its mark is read first when not known yet).
    func boundWaitsForPath(_ id: IntentID, bound: Duration?, mailbox: EngineMailbox, group: inout TrackedDiscardingTaskGroup) {
        guard let bound, let entry = tracking[id]?.bound else {
            return
        }
        tracking[id]?.bound.length = bound
        tracking[id]?.bound.gate = .closed
        guard entry.work == nil else {
            return
        }
        guard let mark = entry.mark else {
            readBound(id, bound: bound, mailbox: mailbox, group: &group)
            return
        }
        armBoundTimer(id, mark: mark, bound: bound, mailbox: mailbox, group: &group)
    }

    /// Closes the gate of `id` after a step that did not move it on (a retry, a wait, a failed check): the next remote
    /// step meets the gate again.
    func closeBoundGate(_ id: IntentID) {
        tracking[id]?.bound.gate = .closed
    }

    /// Forgets the bound's state of `id` and stops its timer: the intent was parked (a Send Now starts its bound again
    /// from the store), or its tracking goes.
    func dropBound(of id: IntentID) {
        if case .timer(let timer) = tracking[id]?.bound.work {
            timer.cancel()
        }
        tracking[id]?.bound = BoundTracking()
    }

    /// Applies the answer of a bound read or hold.
    func boundAnswered(_ id: IntentID, _ answer: BoundAnswer, mailbox: EngineMailbox, group: inout TrackedDiscardingTaskGroup) {
        guard tracking[id] != nil else {
            return
        }
        tracking[id]?.bound.work = nil
        switch answer {
        case .mark(let mark):
            tracking[id]?.bound.mark = mark
            if case .waitingForPath = tracking[id]?.activity, let bound = tracking[id]?.bound.length {
                armBoundTimer(id, mark: mark, bound: bound, mailbox: mailbox, group: &group)
            }
        case .held(let wait):
            // No content: the intent, how long it waited and which clock judged it, so a person's log tells whether a
            // hold ever came from a clock rather than from an hour without a connection.
            Log.intents.notice(
                "intent \(id, privacy: .public) held: it waited for a connection past its bound (waited \(wait.waited.components.seconds, privacy: .public) s, judged on \(wait.judge, privacy: .public))"
            )
            settle(id, .parked(.noConnection))
        case .notPending, .failed:
            // Gone, settled or moved on; or storage trouble, which the next pass at the gate reads again.
            break
        }
    }

    /// The bound timer of `id` with `token` fired: an intent still waiting for the path is held once it has waited its
    /// bound, and one that has not yet waits for the rest.
    func boundDue(_ id: IntentID, token: UInt64, mailbox: EngineMailbox, group: inout TrackedDiscardingTaskGroup) {
        guard case .timer(let timer) = tracking[id]?.bound.work, timer.token == token else {
            return
        }
        tracking[id]?.bound.work = nil
        guard case .waitingForPath = tracking[id]?.activity, let mark = tracking[id]?.bound.mark, let bound = tracking[id]?.bound.length else {
            return
        }
        let now = wallClock.reading()
        let wait = mark.waited(at: now, bound: bound)
        guard wait.waited < bound else {
            holdIntent(id, wait: wait, mailbox: mailbox, group: &group)
            return
        }
        remark(id, mark.anchored(at: now, waited: wait.waited), mailbox: mailbox, group: &group)
    }

    /// How often the mark of an intent waiting for the path is written again: the most of its wait a restart whose time
    /// off the wall clock cannot vouch for (a week or more, or backwards) loses, a crash included.
    static let markRefresh: Duration = .seconds(300)

    /// Writes `mark` as `id`'s, while it is still pending, and answers it, so the bound's timer runs on from it.
    private func remark(_ id: IntentID, _ mark: IntentBoundMark, mailbox: EngineMailbox, group: inout TrackedDiscardingTaskGroup) {
        tracking[id]?.bound.work = .checking
        let writer = writer
        let context = context.context(on: time)
        group.addTask("work.intent.boundMark") {
            let answer: BoundAnswer
            do {
                answer = try await writer.write(.intent(id, TraceID.random()), context: context) { txn throws(StoreFailure) -> BoundAnswer in
                    guard case .found(let header) = try IntentRecords.header(of: id, in: txn), case .pending = header.state,
                        try IntentBound.mark(of: id, in: txn) != nil
                    else {
                        return .notPending
                    }
                    try IntentBound.set(mark, for: id, in: &txn)
                    return .mark(mark)
                }.value
            } catch {
                Log.intents.error("intent \(id, privacy: .public): its connectivity bound could not be marked: \(cases: error)")
                answer = .failed
            }
            mailbox.post(.boundAnswered(id, answer))
        }
    }

    /// Starts the timer that ends when `mark`'s intent has waited `bound`, on the engine's continuous clock; a bound
    /// already waited out holds the intent at once.
    private func armBoundTimer(_ id: IntentID, mark: IntentBoundMark, bound: Duration, mailbox: EngineMailbox, group: inout TrackedDiscardingTaskGroup) {
        let wait = mark.waited(at: wallClock.reading(), bound: bound)
        guard wait.waited < bound else {
            holdIntent(id, wait: wait, mailbox: mailbox, group: &group)
            return
        }
        lastToken += 1
        let timer = EngineTimer(token: lastToken, cancellation: WakeSignal())
        tracking[id]?.bound.work = .timer(timer)
        startCancellableTimer(
            "work.intent.boundTimer", after: min(bound - wait.waited, Self.markRefresh), timer, posting: .boundDue(id, token: timer.token), mailbox: mailbox,
            group: &group)
    }

    /// Reads the mark of `id` in a child task: a mark of this boot as it is; a mark of another boot or of version 4
    /// written again with the wait it has now; none started now.
    private func readBound(_ id: IntentID, bound: Duration, mailbox: EngineMailbox, group: inout TrackedDiscardingTaskGroup) {
        tracking[id]?.bound.work = .checking
        let readers = readers
        let writer = writer
        let wallClock = wallClock
        let context = context.context(on: time)
        group.addTask("work.intent.boundRead") {
            let answer: BoundAnswer
            do {
                let stored = try await readers.read { snapshot throws(StoreFailure) -> IntentBoundMark? in
                    try IntentBound.mark(of: id, in: snapshot)
                }.value
                let now = wallClock.reading()
                if let stored, !stored.needsAnchor(at: now) {
                    answer = .mark(stored)
                } else {
                    // No mark yet, or one of another boot or of version 4: written again on this boot's clock with the wait
                    // it has now, so every later judgement is on the continuous clock alone.
                    answer = try await writer.write(.intent(id, TraceID.random()), context: context) { txn throws(StoreFailure) -> BoundAnswer in
                        guard case .found(let header) = try IntentRecords.header(of: id, in: txn), case .pending = header.state else {
                            return .notPending
                        }
                        let mark: IntentBoundMark
                        if let current = try IntentBound.mark(of: id, in: txn) {
                            guard current.needsAnchor(at: now) else {
                                return .mark(current)
                            }
                            mark = current.anchored(at: now, waited: current.waited(at: now, bound: bound).waited)
                        } else {
                            mark = .act(at: now)
                        }
                        try IntentBound.set(mark, for: id, in: &txn)
                        return .mark(mark)
                    }.value
                }
            } catch {
                Log.intents.error("intent \(id, privacy: .public): its connectivity bound could not be read: \(cases: error)")
                answer = .failed
            }
            mailbox.post(.boundAnswered(id, answer))
        }
    }

    /// Holds `id` in a child task: parks it `noConnection` while it is still pending.
    private func holdIntent(_ id: IntentID, wait: BoundWait, mailbox: EngineMailbox, group: inout TrackedDiscardingTaskGroup) {
        tracking[id]?.bound.work = .holding
        let writer = writer
        let control = IntentControl(kinds: kinds)
        let context = context.context(on: time)
        group.addTask("work.intent.boundHold") {
            let answer: BoundAnswer
            do {
                answer = try await writer.write(.intent(id, TraceID.random()), context: context) { txn throws(StoreFailure) -> BoundAnswer in
                    try control.hold(id, in: &txn) ? .held(wait) : .notPending
                }.value
            } catch {
                Log.intents.error("intent \(id, privacy: .public) could not be held: \(cases: error)")
                answer = .failed
            }
            mailbox.post(.boundAnswered(id, answer))
        }
    }
}

/// What the engine knows of one intent's connectivity bound in this process (`IntentEngine.boundAdmits`).
struct BoundTracking: Sendable {
    /// The bound of the intent's kind on its lane, once a remote step of it was due; nil for a kind without one.
    var length: Duration?
    /// The bound's mark, once read from the store (or written on this boot's clock).
    var mark: IntentBoundMark?
    /// Whether the intent's next remote step meets the bound.
    var gate = BoundGate.closed
    /// The read, hold or timer of the bound on its way.
    var work: BoundWork?
}

/// Whether an intent's next remote step meets its bound.
enum BoundGate: Sendable, Equatable {
    /// It does: the intent comes out of a wait, or the engine has not looked at it yet.
    case closed
    /// It passed the bound and has not waited since.
    case open
}

/// The bound's work on its way for one intent.
enum BoundWork: Sendable {
    /// Its mark is being read.
    case checking
    /// It is being held.
    case holding
    /// The timer that holds it when it has waited its bound while it waits for the path.
    case timer(EngineTimer)
}

extension BoundWork: Equatable {
    /// Equal when both are the same case; timers by token.
    static func == (lhs: BoundWork, rhs: BoundWork) -> Bool {
        switch (lhs, rhs) {
        case (.checking, .checking), (.holding, .holding): true
        case (.timer(let left), .timer(let right)): left.token == right.token
        case (.checking, _), (.holding, _), (.timer, _): false
        }
    }
}

/// What a bound read or hold found.
enum BoundAnswer: Sendable, Equatable {
    /// The bound's mark on this boot's clock.
    case mark(IntentBoundMark)
    /// The intent was held, having waited this long.
    case held(BoundWait)
    /// The intent is no longer pending.
    case notPending
    /// The transaction failed.
    case failed
}

internal import FabricCore
internal import FabricStore

/// The connectivity bound (`IntentKind.connectivityBound`, `IntentBound`, DESIGN 3.12.3): a bounded intent that is still
/// unsent when its `IntentWallClock` reads its bound's deadline (`since + bound`), after waiting for a connection, is held
/// for the person (`ParkReason.noConnection`) instead of going out by itself.
///
/// The engine gates every remote step of a bounded intent that comes out of a wait: its first look in this process
/// (a launch, the lane head ahead of it ending, a Send Now), the path returning, a retry's backoff ending. A step that
/// follows its own intent's progress (`advanced`) passes, so a long upload never holds the message it carries. At the gate
/// the engine reads the deadline from the store once (writing the bound's start when no row has one yet), holds the
/// intent once the deadline passed, and otherwise lets the step start. While the intent waits for the path, a timer on
/// the engine's clock holds it at the deadline, so a Mac that stays offline shows the held row an hour after the act.
/// The hold is a write that parks the row only while it is still pending, and no step of the intent starts while a read
/// or a hold of its bound is on its way.
extension IntentEngine {
    /// Whether a remote step of `id`, whose kind's bound is `bound`, may start now. A closed gate with an unknown deadline
    /// starts its read and answers no; a passed deadline starts the hold and answers no; otherwise the gate opens until
    /// the step ends in another wait.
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
        guard let deadline = entry.deadline else {
            readBound(id, bound: bound, mailbox: mailbox, group: &group)
            return false
        }
        guard wallClock.now() < deadline else {
            holdIntent(id, mailbox: mailbox, group: &group)
            return false
        }
        tracking[id]?.bound.gate = .open
        return true
    }

    /// Notes that `id`, whose kind's bound is `bound`, waits for the path: its gate closes, and a timer holds it at its
    /// deadline unless the path returns first (its deadline is read first when not known yet).
    func boundWaitsForPath(_ id: IntentID, bound: Duration?, mailbox: EngineMailbox, group: inout TrackedDiscardingTaskGroup) {
        guard let bound, let entry = tracking[id]?.bound else {
            return
        }
        tracking[id]?.bound.length = bound
        tracking[id]?.bound.gate = .closed
        guard entry.work == nil else {
            return
        }
        guard let deadline = entry.deadline else {
            readBound(id, bound: bound, mailbox: mailbox, group: &group)
            return
        }
        armBoundTimer(id, deadline: deadline, mailbox: mailbox, group: &group)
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
        case .deadline(let deadline):
            tracking[id]?.bound.deadline = deadline
            if case .waitingForPath = tracking[id]?.activity {
                armBoundTimer(id, deadline: deadline, mailbox: mailbox, group: &group)
            }
        case .held:
            Log.intents.notice("intent \(id, privacy: .public) held: it waited for a connection past its bound")
            settle(id, .parked(.noConnection))
        case .notPending, .failed:
            // Gone, settled or moved on; or storage trouble, which the next pass at the gate reads again.
            break
        }
    }

    /// The bound timer of `id` with `token` fired: an intent still waiting for the path is held, one whose deadline is
    /// still ahead (the wall clock moved back) waits again.
    func boundDue(_ id: IntentID, token: UInt64, mailbox: EngineMailbox, group: inout TrackedDiscardingTaskGroup) {
        guard case .timer(let timer) = tracking[id]?.bound.work, timer.token == token else {
            return
        }
        tracking[id]?.bound.work = nil
        guard case .waitingForPath = tracking[id]?.activity, let deadline = tracking[id]?.bound.deadline else {
            return
        }
        armBoundTimer(id, deadline: deadline, mailbox: mailbox, group: &group)
    }

    /// Starts the timer that ends at `deadline` on the wall clock, measured on the engine's clock; a deadline already
    /// passed holds the intent at once.
    private func armBoundTimer(_ id: IntentID, deadline: ServerInstant, mailbox: EngineMailbox, group: inout TrackedDiscardingTaskGroup) {
        let now = wallClock.now()
        guard now < deadline else {
            holdIntent(id, mailbox: mailbox, group: &group)
            return
        }
        lastToken += 1
        let timer = EngineTimer(token: lastToken, cancellation: WakeSignal())
        tracking[id]?.bound.work = .timer(timer)
        startCancellableTimer(
            "work.intent.boundTimer", after: now.duration(to: deadline), timer, posting: .boundDue(id, token: timer.token), mailbox: mailbox,
            group: &group)
    }

    /// Reads the deadline of `id` in a child task, starting its bound now when no row has one.
    private func readBound(_ id: IntentID, bound: Duration, mailbox: EngineMailbox, group: inout TrackedDiscardingTaskGroup) {
        tracking[id]?.bound.work = .checking
        let readers = readers
        let writer = writer
        let wallClock = wallClock
        let context = context.context(on: time)
        group.addTask("work.intent.boundRead") {
            let answer: BoundAnswer
            do {
                let stored = try await readers.read { snapshot throws(StoreFailure) -> ServerInstant? in
                    try IntentBound.since(of: id, in: snapshot)
                }.value
                if let stored {
                    answer = .deadline(stored.advanced(by: bound))
                } else {
                    let now = wallClock.now()
                    answer = try await writer.write(.intent(id, TraceID.random()), context: context) { txn throws(StoreFailure) -> BoundAnswer in
                        guard case .found(let header) = try IntentRecords.header(of: id, in: txn), case .pending = header.state else {
                            return .notPending
                        }
                        if let since = try IntentBound.since(of: id, in: txn) {
                            return .deadline(since.advanced(by: bound))
                        }
                        try IntentBound.set(now, for: id, in: &txn)
                        return .deadline(now.advanced(by: bound))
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
    private func holdIntent(_ id: IntentID, mailbox: EngineMailbox, group: inout TrackedDiscardingTaskGroup) {
        tracking[id]?.bound.work = .holding
        let writer = writer
        let control = IntentControl(kinds: kinds)
        let context = context.context(on: time)
        group.addTask("work.intent.boundHold") {
            let answer: BoundAnswer
            do {
                answer = try await writer.write(.intent(id, TraceID.random()), context: context) { txn throws(StoreFailure) -> BoundAnswer in
                    try control.hold(id, in: &txn) ? .held : .notPending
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
    /// When the bound passes, on the `IntentWallClock`, once read from the store.
    var deadline: ServerInstant?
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
    /// Its deadline is being read.
    case checking
    /// It is being held.
    case holding
    /// The timer that holds it at the deadline while it waits for the path.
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
    /// The bound passes at this instant.
    case deadline(ServerInstant)
    /// The intent was held.
    case held
    /// The intent is no longer pending.
    case notPending
    /// The transaction failed.
    case failed
}

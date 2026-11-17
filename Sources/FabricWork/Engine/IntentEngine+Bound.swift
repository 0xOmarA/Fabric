internal import FabricCore
internal import FabricStore

/// The connectivity bound (`IntentKind.connectivityBound`, `IntentBoundMark`, DESIGN 3.12.3). How long an intent has
/// waited is judged on the machine's continuous clock (`IntentBoundMark.waited(at:bound:)`), never on the homeserver's
/// clock or a wall clock that can be set.
///
/// The engine gates every remote step of a bounded intent that comes out of a wait: its first look in this process (a
/// launch, the lane head ahead of it ending, a Send Now), the path returning, a retry's backoff ending. A step that
/// follows its own intent's progress (`advanced`) passes, so a long upload never holds the message it carries. At the gate
/// the engine reads the intent's mark once (writing one when no row has one yet, and writing it again on this boot's
/// clock when it is of another boot or of version 4), then:
///
/// - `hold`: once the intent has waited its bound, it is held for the person (`ParkReason.noConnection`), unless the
///   connection was known to work before it had (`ConnectionEvidence`): then the intent waited behind a held one or for
///   a slow server, not for a connection, and it goes in the queue's order.
/// - `drop`: once it has waited its bound, or when it was made before this engine started (a quit, a crash), it is
///   dropped and nothing is sent.
///
/// While the intent waits for the path, a timer on the engine's continuous clock acts when the rest of its bound has run,
/// so a Mac that stays offline shows the held row an hour after the act; for a `hold` bound it fires at least every five
/// minutes and writes the mark again (`markRefresh`). The hold and the drop are writes that act only while the row is
/// still pending, and no step of the intent starts while a read, a hold or a drop of its bound is on its way.
extension IntentEngine {
    /// Whether a remote step of `id`, whose kind's bound is `bound`, may start now. A closed gate with no mark read starts
    /// its read and answers no; a bound waited out starts the hold or the drop and answers no; otherwise the gate opens
    /// until the step ends in another wait.
    func boundAdmits(_ id: IntentID, bound: ConnectivityBound, mailbox: EngineMailbox, group: inout TrackedDiscardingTaskGroup) -> Bool {
        guard var entry = tracking[id]?.bound else {
            return true
        }
        entry.length = bound
        switch entry.work {
        case .checking, .holding:
            tracking[id]?.bound = entry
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
        switch verdict(mark: mark, bound: bound, waitingForPath: false) {
        case .admit:
            tracking[id]?.bound.gate = .open
            return true
        case .hold(let wait):
            holdIntent(id, wait: wait, mailbox: mailbox, group: &group)
            return false
        case .drop:
            dropIntent(id, mailbox: mailbox, group: &group)
            return false
        }
    }

    /// Notes that `id`, whose kind's bound is `bound`, waits for the path: its gate closes, and a timer acts when the rest
    /// of its bound has run unless the path returns first (its mark is read first when not known yet).
    func boundWaitsForPath(_ id: IntentID, bound: ConnectivityBound?, mailbox: EngineMailbox, group: inout TrackedDiscardingTaskGroup) {
        guard let bound, let entry = tracking[id]?.bound else {
            return
        }
        tracking[id]?.bound.length = bound
        tracking[id]?.bound.gate = .closed
        guard entry.work == nil else {
            return
        }
        forgetRenewableStart(of: id)
        guard let mark = tracking[id]?.bound.mark else {
            readBound(id, bound: bound, mailbox: mailbox, group: &group)
            return
        }
        armBoundTimer(id, mark: mark, bound: bound, mailbox: mailbox, group: &group)
    }

    /// Closes the gate of `id` after a step that did not move it on (a retry, a wait, a failed check): the next remote
    /// step meets the gate again.
    func closeBoundGate(_ id: IntentID) {
        tracking[id]?.bound.gate = .closed
        forgetRenewableStart(of: id)
    }

    /// Forgets the mark of a `drop`-bound intent, which each newer state of its notice renews in the store
    /// (`IntentCreator.renewBound`): the next gate reads it again, so a notice the person renewed a second ago is not
    /// dropped on the moment its first state had.
    private func forgetRenewableStart(of id: IntentID) {
        if case .drop = tracking[id]?.bound.length {
            tracking[id]?.bound.mark = nil
        }
    }

    /// Forgets the bound's state of `id` and stops its timer: the intent was parked (a Send Now starts its bound again
    /// from the store), or its tracking goes.
    func dropBound(of id: IntentID) {
        if case .timer(let timer) = tracking[id]?.bound.work {
            timer.cancel()
        }
        tracking[id]?.bound = BoundTracking()
    }

    /// Applies the answer of a bound read, mark, hold or drop.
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
        case .dropped:
            Log.intents.notice("intent \(id, privacy: .public) dropped: it was too old to send")
            settle(id, .removed)
        case .kept:
            // Its kind keeps it whatever its age: it goes now, or once the path returns.
            tracking[id]?.bound.gate = .open
        case .notPending, .failed:
            // Gone, settled or moved on; or storage trouble, which the next pass at the gate reads again.
            break
        }
    }

    /// The bound timer of `id` with `token` fired: an intent still waiting for the path is held or dropped once it has
    /// waited its bound; a `hold`-bound one that has not yet has its mark written again and waits for the rest.
    func boundDue(_ id: IntentID, token: UInt64, mailbox: EngineMailbox, group: inout TrackedDiscardingTaskGroup) {
        guard case .timer(let timer) = tracking[id]?.bound.work, timer.token == token else {
            return
        }
        tracking[id]?.bound.work = nil
        guard case .waitingForPath = tracking[id]?.activity, let bound = tracking[id]?.bound.length else {
            return
        }
        forgetRenewableStart(of: id)
        guard let mark = tracking[id]?.bound.mark else {
            readBound(id, bound: bound, mailbox: mailbox, group: &group)
            return
        }
        guard case .hold = bound else {
            armBoundTimer(id, mark: mark, bound: bound, mailbox: mailbox, group: &group)
            return
        }
        let now = wallClock.reading()
        let wait = mark.waited(at: now, bound: bound.length)
        guard wait.waited < bound.length else {
            holdIntent(id, wait: wait, mailbox: mailbox, group: &group)
            return
        }
        remark(id, mark.anchored(at: now, waited: wait.waited), mailbox: mailbox, group: &group)
    }

    /// How often the mark of a `hold`-bound intent waiting for the path is written again: the most of its wait a restart
    /// whose time off the wall clock cannot vouch for (a week or more, or backwards) loses, a crash included.
    static let markRefresh: Duration = .seconds(300)

    /// Notes what the path or a request just showed of the connection (`ConnectionEvidence`).
    func noteConnection(_ sign: ConnectionSign) {
        switch (sign, connection) {
        case (.lost, _):
            connection = .down
        case (.working, .down):
            connection = .since(wallClock.reading())
        case (.working, .since):
            break
        }
    }

    /// What a bounded intent with `mark` meets now.
    private func verdict(mark: IntentBoundMark, bound: ConnectivityBound, waitingForPath: Bool) -> BoundVerdict {
        let wait = mark.waited(at: wallClock.reading(), bound: bound.length)
        switch bound {
        case .drop:
            // Made before this engine started (a quit, a crash): the notice's moment has gone.
            let madeBefore = mark.waited(at: startedAt, bound: bound.length).waited > .zero
            return madeBefore || wait.waited >= bound.length ? .drop : .admit
        case .hold:
            guard wait.waited >= bound.length else {
                return .admit
            }
            // The intent had not waited its bound when the connection was known to work again: it waited for something
            // else (a held one ahead, a slow server). A connection that came back only after it had waited the bound
            // found it waiting a full hour without one.
            if !waitingForPath, case .since(let connected) = connection, mark.waited(at: connected, bound: bound.length).waited < bound.length {
                return .admit
            }
            return .hold(wait)
        }
    }

    /// Starts the timer that ends when `mark`'s intent has waited `bound`, on the engine's continuous clock (for a `hold`
    /// bound at most `markRefresh` away); a bound already waited out acts at once.
    private func armBoundTimer(
        _ id: IntentID, mark: IntentBoundMark, bound: ConnectivityBound, mailbox: EngineMailbox, group: inout TrackedDiscardingTaskGroup
    ) {
        switch verdict(mark: mark, bound: bound, waitingForPath: true) {
        case .hold(let wait):
            holdIntent(id, wait: wait, mailbox: mailbox, group: &group)
            return
        case .drop:
            dropIntent(id, mailbox: mailbox, group: &group)
            return
        case .admit:
            break
        }
        let remaining = bound.length - mark.waited(at: wallClock.reading(), bound: bound.length).waited
        guard remaining > .zero else {
            // Admitted with nothing left to wait (a kept notice): no timer, so nothing spins; the next gate decides.
            return
        }
        let after: Duration =
            switch bound {
            case .hold: min(remaining, Self.markRefresh)
            case .drop: remaining
            }
        lastToken += 1
        let timer = EngineTimer(token: lastToken, cancellation: WakeSignal())
        tracking[id]?.bound.work = .timer(timer)
        startCancellableTimer("work.intent.boundTimer", after: after, timer, posting: .boundDue(id, token: timer.token), mailbox: mailbox, group: &group)
    }

    /// Reads the mark of `id` in a child task: a mark of this boot as it is; a mark of another boot or of version 4
    /// written again with the wait it has now; none started now.
    private func readBound(_ id: IntentID, bound: ConnectivityBound, mailbox: EngineMailbox, group: inout TrackedDiscardingTaskGroup) {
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
                            mark = current.anchored(at: now, waited: current.waited(at: now, bound: bound.length).waited)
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

    /// Writes `mark` as `id`'s, while it is still pending, and answers it, so the bound's timer runs on from it.
    private func remark(_ id: IntentID, _ mark: IntentBoundMark, mailbox: EngineMailbox, group: inout TrackedDiscardingTaskGroup) {
        boundWrite(id, label: "work.intent.boundMark", mailbox: mailbox, group: &group) { _, txn throws(StoreFailure) in
            guard case .found(let header) = try IntentRecords.header(of: id, in: txn), case .pending = header.state,
                try IntentBound.mark(of: id, in: txn) != nil
            else {
                return .notPending
            }
            try IntentBound.set(mark, for: id, in: &txn)
            return .mark(mark)
        }
    }

    /// Holds `id` in a child task: parks it `noConnection` while it is still pending.
    private func holdIntent(_ id: IntentID, wait: BoundWait, mailbox: EngineMailbox, group: inout TrackedDiscardingTaskGroup) {
        boundWrite(id, label: "work.intent.boundHold", mailbox: mailbox, group: &group) { control, txn throws(StoreFailure) in
            try control.hold(id, in: &txn) ? .held(wait) : .notPending
        }
    }

    /// Drops `id` in a child task: deletes it while it is still pending.
    private func dropIntent(_ id: IntentID, mailbox: EngineMailbox, group: inout TrackedDiscardingTaskGroup) {
        boundWrite(id, label: "work.intent.boundDrop", mailbox: mailbox, group: &group) { control, txn throws(StoreFailure) in
            switch try control.drop(id, in: &txn) {
            case .dropped: .dropped
            case .kept: .kept
            case .notPending: .notPending
            }
        }
    }

    /// Runs one bound write of `id` in a child task and posts its answer.
    private func boundWrite(
        _ id: IntentID, label: String, mailbox: EngineMailbox, group: inout TrackedDiscardingTaskGroup,
        _ body: @escaping @Sendable (IntentControl, inout WriteTransaction) throws(StoreFailure) -> BoundAnswer
    ) {
        tracking[id]?.bound.work = .holding
        let writer = writer
        let control = IntentControl(kinds: kinds)
        let context = context.context(on: time)
        group.addTask(label) {
            let answer: BoundAnswer
            do {
                answer = try await writer.write(.intent(id, TraceID.random()), context: context) { txn throws(StoreFailure) -> BoundAnswer in
                    try body(control, &txn)
                }.value
            } catch {
                Log.intents.error("intent \(id, privacy: .public): its bound could not be applied: \(cases: error)")
                answer = .failed
            }
            mailbox.post(.boundAnswered(id, answer))
        }
    }
}

/// What the engine knows of one intent's connectivity bound in this process (`IntentEngine.boundAdmits`).
struct BoundTracking: Sendable {
    /// The bound of the intent's kind on its lane, once a remote step of it was due; nil for a kind without one.
    var length: ConnectivityBound?
    /// The bound's mark, once read from the store (or written on this boot's clock).
    var mark: IntentBoundMark?
    /// Whether the intent's next remote step meets the bound.
    var gate = BoundGate.closed
    /// The read, mark, hold, drop or timer of the bound on its way.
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
    /// It is being marked, held or dropped.
    case holding
    /// The timer that acts when its bound has run (or the mark is due again) while it waits for the path.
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

/// What a bound read, mark, hold or drop found.
enum BoundAnswer: Sendable, Equatable {
    /// The bound's mark on this boot's clock.
    case mark(IntentBoundMark)
    /// The intent was held, having waited this long.
    case held(BoundWait)
    /// The intent was dropped.
    case dropped
    /// Its kind kept it although its bound passed.
    case kept
    /// The intent is no longer pending.
    case notPending
    /// The transaction failed.
    case failed
}

/// What a bounded intent meets at the gate.
enum BoundVerdict: Sendable, Equatable {
    /// Its step starts.
    case admit
    /// It is held for the person, having waited this long.
    case hold(BoundWait)
    /// It is dropped.
    case drop
}

/// Whether the engine knows the connection to work, on the bound's clock (`IntentEngine.connection`): since the path last
/// came up (or this engine started with it up), or since a request answered after one failed for want of connectivity.
enum ConnectionEvidence: Sendable, Equatable {
    /// The path is down, or the last request failed for want of connectivity.
    case down
    /// It has worked since this reading.
    case since(BoundReading)
}

/// What the path or a request just showed of the connection.
enum ConnectionSign: Sendable, Equatable {
    /// The path went down, or a request failed for want of connectivity.
    case lost
    /// The path came up, or a remote step got an answer.
    case working
}

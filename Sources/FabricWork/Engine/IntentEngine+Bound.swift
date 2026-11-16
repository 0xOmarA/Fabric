internal import FabricCore
internal import FabricStore

/// The connectivity bound (`IntentKind.connectivityBound`, `IntentBound`, DESIGN 3.12.3).
///
/// The engine gates every remote step of a bounded intent that comes out of a wait: its first look in this process (a
/// launch, the lane head ahead of it ending, a Send Now), the path returning, a retry's backoff ending. A step that
/// follows its own intent's progress (`advanced`) passes, so a long upload never holds the message it carries. At the gate
/// the engine reads the instant the bound runs from once (writing it when no row has one yet), then:
///
/// - `hold`: once the bound passed, the intent is held for the person (`ParkReason.noConnection`), unless the connection
///   was known to work when the bound passed (`ConnectionEvidence`): then the intent waited behind a held one or for a
///   slow server, not for a connection, and it goes in the queue's order.
/// - `drop`: once the bound passed, or when the intent was made before this engine started (a quit, a crash), it is
///   dropped and nothing is sent.
///
/// While the intent waits for the path, a timer on the engine's clock acts at the deadline, so a Mac that stays offline
/// shows the held row an hour after the act. The hold and the drop are writes that act only while the row is still
/// pending, and no step of the intent starts while a read, a hold or a drop of its bound is on its way.
extension IntentEngine {
    /// Whether a remote step of `id`, whose kind's bound is `bound`, may start now. A closed gate with an unknown start
    /// starts its read and answers no; a passed bound starts the hold or the drop and answers no; otherwise the gate opens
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
        guard let since = entry.since else {
            readBound(id, bound: bound, mailbox: mailbox, group: &group)
            return false
        }
        switch verdict(since: since, bound: bound, waitingForPath: false) {
        case .admit:
            tracking[id]?.bound.gate = .open
            return true
        case .hold:
            holdIntent(id, mailbox: mailbox, group: &group)
            return false
        case .drop:
            dropIntent(id, mailbox: mailbox, group: &group)
            return false
        }
    }

    /// Notes that `id`, whose kind's bound is `bound`, waits for the path: its gate closes, and a timer acts at its
    /// deadline unless the path returns first (its start is read first when not known yet).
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
        guard let since = tracking[id]?.bound.since else {
            readBound(id, bound: bound, mailbox: mailbox, group: &group)
            return
        }
        armBoundTimer(id, since: since, bound: bound, mailbox: mailbox, group: &group)
    }

    /// Closes the gate of `id` after a step that did not move it on (a retry, a wait, a failed check): the next remote
    /// step meets the gate again.
    func closeBoundGate(_ id: IntentID) {
        tracking[id]?.bound.gate = .closed
        forgetRenewableStart(of: id)
    }

    /// Forgets the start of a `drop`-bound intent, which each newer state of its notice renews in the store
    /// (`IntentCreator.renewBound`): the next gate reads it again, so a notice the person renewed a second ago is not
    /// dropped on the instant its first state had.
    private func forgetRenewableStart(of id: IntentID) {
        if case .drop = tracking[id]?.bound.length {
            tracking[id]?.bound.since = nil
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

    /// Applies the answer of a bound read, hold or drop.
    func boundAnswered(_ id: IntentID, _ answer: BoundAnswer, mailbox: EngineMailbox, group: inout TrackedDiscardingTaskGroup) {
        guard tracking[id] != nil else {
            return
        }
        tracking[id]?.bound.work = nil
        switch answer {
        case .since(let since):
            tracking[id]?.bound.since = since
            if case .waitingForPath = tracking[id]?.activity, let bound = tracking[id]?.bound.length {
                armBoundTimer(id, since: since, bound: bound, mailbox: mailbox, group: &group)
            }
        case .held:
            Log.intents.notice("intent \(id, privacy: .public) held: it waited for a connection past its bound")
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

    /// The bound timer of `id` with `token` fired: an intent still waiting for the path is held or dropped, one whose
    /// deadline is still ahead (the wall clock moved back) waits again.
    func boundDue(_ id: IntentID, token: UInt64, mailbox: EngineMailbox, group: inout TrackedDiscardingTaskGroup) {
        guard case .timer(let timer) = tracking[id]?.bound.work, timer.token == token else {
            return
        }
        tracking[id]?.bound.work = nil
        guard case .waitingForPath = tracking[id]?.activity, let bound = tracking[id]?.bound.length else {
            return
        }
        forgetRenewableStart(of: id)
        guard let since = tracking[id]?.bound.since else {
            readBound(id, bound: bound, mailbox: mailbox, group: &group)
            return
        }
        armBoundTimer(id, since: since, bound: bound, mailbox: mailbox, group: &group)
    }

    /// Notes what the path or a request just showed of the connection (`ConnectionEvidence`).
    func noteConnection(_ sign: ConnectionSign) {
        switch (sign, connection) {
        case (.lost, _):
            connection = .down
        case (.working, .down):
            connection = .since(wallClock.now())
        case (.working, .since):
            break
        }
    }

    /// What a bounded intent that started at `since` meets now.
    private func verdict(since: ServerInstant, bound: ConnectivityBound, waitingForPath: Bool) -> BoundVerdict {
        let now = wallClock.now()
        let deadline = since.advanced(by: bound.length)
        switch bound {
        case .drop:
            return since < startedAt || now >= deadline ? .drop : .admit
        case .hold:
            guard now >= deadline else {
                return .admit
            }
            // The bound passed while the connection was known to work: the intent waited for something else. A connection
            // that came back only at the deadline found it waiting a full hour without one.
            if !waitingForPath, case .since(let connected) = connection, connected < deadline {
                return .admit
            }
            return .hold
        }
    }

    /// Starts the timer that ends at the bound's deadline on the wall clock, measured on the engine's clock; a bound
    /// already passed acts at once.
    private func armBoundTimer(
        _ id: IntentID, since: ServerInstant, bound: ConnectivityBound, mailbox: EngineMailbox, group: inout TrackedDiscardingTaskGroup
    ) {
        switch verdict(since: since, bound: bound, waitingForPath: true) {
        case .hold:
            holdIntent(id, mailbox: mailbox, group: &group)
            return
        case .drop:
            dropIntent(id, mailbox: mailbox, group: &group)
            return
        case .admit:
            break
        }
        let remaining = wallClock.now().duration(to: since.advanced(by: bound.length))
        guard remaining > .zero else {
            // Admitted with nothing left to wait (a kept notice): no timer, so nothing spins; the next gate decides.
            return
        }
        lastToken += 1
        let timer = EngineTimer(token: lastToken, cancellation: WakeSignal())
        tracking[id]?.bound.work = .timer(timer)
        startCancellableTimer(
            "work.intent.boundTimer", after: remaining, timer, posting: .boundDue(id, token: timer.token), mailbox: mailbox, group: &group)
    }

    /// Reads the instant the bound of `id` runs from in a child task, starting it now when no row has one.
    private func readBound(_ id: IntentID, bound: ConnectivityBound, mailbox: EngineMailbox, group: inout TrackedDiscardingTaskGroup) {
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
                    answer = .since(stored)
                } else {
                    let now = wallClock.now()
                    answer = try await writer.write(.intent(id, TraceID.random()), context: context) { txn throws(StoreFailure) -> BoundAnswer in
                        guard case .found(let header) = try IntentRecords.header(of: id, in: txn), case .pending = header.state else {
                            return .notPending
                        }
                        if let since = try IntentBound.since(of: id, in: txn) {
                            return .since(since)
                        }
                        try IntentBound.set(now, for: id, in: &txn)
                        return .since(now)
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
        boundWrite(id, label: "work.intent.boundHold", mailbox: mailbox, group: &group) { control, txn throws(StoreFailure) in
            try control.hold(id, in: &txn) ? .held : .notPending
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
    /// The instant the bound runs from, on the `IntentWallClock`, once read from the store.
    var since: ServerInstant?
    /// Whether the intent's next remote step meets the bound.
    var gate = BoundGate.closed
    /// The read, hold, drop or timer of the bound on its way.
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
    /// Its start is being read.
    case checking
    /// It is being held or dropped.
    case holding
    /// The timer that acts at the deadline while it waits for the path.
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

/// What a bound read, hold or drop found.
enum BoundAnswer: Sendable, Equatable {
    /// The bound runs from this instant.
    case since(ServerInstant)
    /// The intent was held.
    case held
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
    /// It is held for the person.
    case hold
    /// It is dropped.
    case drop
}

/// Whether the engine knows the connection to work, on the wall clock (`IntentEngine.connection`): since the path last
/// came up (or this engine started with it up), or since a request answered after one failed for want of connectivity.
enum ConnectionEvidence: Sendable, Equatable {
    /// The path is down, or the last request failed for want of connectivity.
    case down
    /// It has worked since this instant.
    case since(ServerInstant)
}

/// What the path or a request just showed of the connection.
enum ConnectionSign: Sendable, Equatable {
    /// The path went down, or a request failed for want of connectivity.
    case lost
    /// The path came up, or a remote step got an answer.
    case working
}

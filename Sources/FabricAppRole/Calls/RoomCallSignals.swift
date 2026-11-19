package import FabricCore
internal import FabricJSON
package import FabricStore
internal import FabricSync
package import FabricVoIP
package import FabricWork
internal import Synchronization
internal import os

/// The production `CallSignalSender` of an account (ES 1.6.4): each signal is a `sync.sendRoomEvent` command on the
/// call's own lane (`LaneKey.call(room, call)`), so invite, candidates and hangup stay ordered among themselves and a
/// parked message of the room never holds a call event back; encryption in E2EE rooms is the send's, as for any event.
///
/// Progress is read from the account's store at each commit its change feed carries: the send's `outgoing` row moving
/// to `sending` is the first transmit attempt (time before it, waiting for key shares or the identity gate, does not
/// count towards the signalling deadline, R1-IC-12); a row that is `sent`, or a transaction the store linked to its
/// event, is delivered; a `failed` row is refused. `run()` is the one task that follows every pending signal, owned by
/// the account's call parts, so the sender starts no task of its own. A read that fails is tried again after a pause on
/// `time` (`retryPause`, doubling up to `retryPauseLimit`), since the commit it missed may be the send's last: without it
/// a delivered event would end its call at the signalling deadline as a server Fabric could not reach.
///
/// ```swift
/// let signals = RoomCallSignals(commands: surface.commands, readers: surface.readers, feed: surface.feed, time: time)
/// group.addTask { await signals.run() }
/// ```
nonisolated package final class RoomCallSignals: CallSignalSender {
    /// The account's commands.
    private let commands: any CommandSubmitter
    /// The account's reader pool.
    private let readers: ReaderPool
    /// The account's UI feed.
    private let feed: ChangeFeed
    /// The clock of the pause before a failed read is tried again; none tries again only at the next commit.
    private let time: TimeSource?
    /// The first pause after a failed read.
    static let retryPause = Duration.seconds(1)
    /// The longest pause between reads that keep failing.
    static let retryPauseLimit = Duration.seconds(8)
    /// The signals not yet delivered or failed.
    private let pending = Mutex<[PendingSignal]>([])
    /// Moves each time a signal stops being followed (delivered, failed or cancelled), so `allSent(by:on:)` wakes.
    private let left = WakeSignal()
    /// Wakes `run()` when a signal was added.
    private let added: TrackedStream<Void>.Continuation
    /// The wakeups of `run()`, a tracked wait (backbone 3.7).
    private let wakeups: TrackedStream<Void>

    /// A sender submitting through `commands` and following through `readers` and `feed`, trying a failed read again on
    /// `time`.
    package init(commands: any CommandSubmitter, readers: ReaderPool, feed: ChangeFeed, time: TimeSource? = nil) {
        self.commands = commands
        self.readers = readers
        self.feed = feed
        self.time = time
        let pair = TrackedStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        wakeups = pair.stream
        added = pair.continuation
    }

    /// The signals being followed (tests and diagnostics).
    package var followed: Int {
        pending.withLock { $0.count }
    }

    /// Records `signal` as a send on the call's lane; its progress reaches `reporter` from `run()`.
    package func submit(_ signal: OutgoingCallSignal, reporter: CallSignalReporter) async throws(CallSignalFailure) {
        let draft = signal.revealForSending()
        guard case .object(let content) = draft.content, let type = try? EventType(draft.type) else {
            throw .notSubmitted
        }
        let transaction = TransactionId.generate()
        let send = SendRoomEventCommand(
            room: signal.call.room, transaction: transaction, lane: .call(signal.call.call), eventType: type, content: content, kind: .callSignal)
        do {
            _ = try await commands.submit(try RoomCommands.command(send, lane: send.queue))
        } catch {
            Log.voip.error("a call signal could not be recorded: \(cases: error)")
            throw .notSubmitted
        }
        pending.withLock { $0.append(PendingSignal(call: signal.call, transaction: transaction, reporter: reporter, stage: .recorded)) }
        added.yield(())
    }

    /// Cancels every signal of `call` that is not delivered yet; nothing more is reported for them.
    package func cancelPending(_ call: CallKey) async {
        let cancelled = pending.withLock { pending in
            let matching = pending.filter { $0.call == call }
            pending.removeAll { $0.call == call }
            return matching
        }
        left.notify()
        for signal in cancelled {
            await cancel(signal.transaction, in: call)
        }
    }

    /// Cancels the send of `transaction` in `call`'s room.
    private func cancel(_ transaction: TransactionId, in call: CallKey) async {
        do {
            _ = try await commands.submit(try RoomCommands.command(CancelOutgoingCommand(room: call.room, item: transaction), lane: .independent))
        } catch {
            Log.voip.error("a call signal could not be cancelled: \(cases: error)")
        }
    }

    /// Follows every pending signal until the calling task is cancelled: at each commit of the feed and each added
    /// signal, reads their sends and reports what changed.
    package func run() async {
        let subscription = feed.subscribeToEveryCommit()
        let commits = subscription.wakeups
        let added = wakeups
        await withTrackedTaskGroup(in: Activity.current, of: Void.self) { group in
            let pair = TrackedStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
            let merged = pair.stream
            let ticks = pair.continuation
            group.addTask("callSignals.commits") {
                for await _ in commits {
                    ticks.yield(())
                }
            }
            group.addTask("callSignals.added") {
                for await _ in added {
                    ticks.yield(())
                }
            }
            let clock = time.map { OpenedClock.continuous(of: $0) }
            group.addTask("callSignals.check") {
                for await _ in merged {
                    _ = subscription.drain()
                    await self.checkUntilRead(on: clock)
                }
            }
            await group.next()
            group.cancelAll()
        }
    }

    /// Reads the sends of the pending signals, and on a failed read reads again after a growing pause on `clock` until a
    /// read succeeds or the task is cancelled.
    private func checkUntilRead(on clock: OpenedClock?) async {
        var pause = Self.retryPause
        while !(await check()), let clock {
            do {
                try await clock.sleep(for: pause)
            } catch {
                return
            }
            pause = min(pause * 2, Self.retryPauseLimit)
        }
    }

    /// Reads the sends of the pending signals once and reports each change; false when the store could not be read.
    @discardableResult
    package func check() async -> Bool {
        let signals = pending.withLock { $0 }
        guard !signals.isEmpty else {
            return true
        }
        let states: [SendState]
        do {
            states = try await readers.read { snapshot throws(StoreFailure) -> [SendState] in
                var found: [SendState] = []
                for signal in signals {
                    found.append(try Self.state(of: signal.transaction, in: snapshot))
                }
                return found
            }.value
        } catch {
            Log.voip.error("call signal progress could not be read: \(cases: error)")
            return false
        }
        for (signal, state) in zip(signals, states) {
            await advance(signal, to: state)
        }
        return true
    }

    /// Reports the step from `signal`'s stage to `state` and keeps or drops it.
    private func advance(_ signal: PendingSignal, to state: SendState) async {
        switch (signal.stage, state) {
        case (.recorded, .transmitting):
            update(signal.transaction, to: .transmitting)
            await signal.reporter.report(.transmitAttempted)
        case (.recorded, .delivered(let event)):
            drop(signal.transaction)
            await signal.reporter.report(.transmitAttempted)
            await signal.reporter.report(.delivered(event))
        case (.transmitting, .delivered(let event)):
            drop(signal.transaction)
            await signal.reporter.report(.delivered(event))
        case (_, .failed(let failure)):
            drop(signal.transaction)
            await signal.reporter.report(.failed(failure))
        case (_, .held):
            drop(signal.transaction)
            await cancel(signal.transaction, in: signal.call)
            await signal.reporter.report(.failed(.identityUnconfirmed))
        case (_, .waiting), (.transmitting, .transmitting):
            break
        }
    }

    /// Moves a pending signal to `stage`.
    private func update(_ transaction: TransactionId, to stage: SignalStage) {
        pending.withLock { pending in
            guard let index = pending.firstIndex(where: { $0.transaction == transaction }) else {
                return
            }
            pending[index].stage = stage
        }
    }

    /// Stops following a signal.
    private func drop(_ transaction: TransactionId) {
        pending.withLock { $0.removeAll { $0.transaction == transaction } }
        left.notify()
    }

    /// Returns once no signal is followed any more (each delivered, failed or cancelled), or at `deadline` of `clock`,
    /// whichever comes first: whether every signal was delivered or ended by then. Progress comes from `run()`, which must
    /// be running for the wait to end before its deadline. A Quit and a sign-out wait here for the hang-ups they sent
    /// while this process still sends for the account.
    package func allSent(by deadline: ClockReading, on clock: OpenedClock) async -> SignalsSent {
        while true {
            let generation = left.generation
            let remaining = followed
            guard remaining > 0 else {
                return .sent
            }
            switch await clock.wait(until: deadline, or: left, since: generation) {
            case .signalled:
                continue
            case .deadline, .cancelled:
                return .unsent(remaining)
            }
        }
    }

    /// Where the send of `transaction` stands in `snapshot`.
    private static func state(of transaction: TransactionId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> SendState {
        if let linked = try snapshot.query(LinkedEventQuery.byTransaction, transaction.rawValue).first,
            case .interned(let event) = try snapshot.identifier(of: linked)
        {
            return .delivered(event)
        }
        guard let row = try snapshot.query(OutgoingPhaseQuery.byTransaction, transaction.rawValue).first else {
            return .waiting
        }
        switch row.phase {
        case .sending:
            return .transmitting
        case .sent:
            guard let nid = row.event, case .interned(let event) = try snapshot.identifier(of: nid) else {
                return .transmitting
            }
            return .delivered(event)
        case .failed:
            return .failed(row.failure)
        case .blocked where row.heldForIdentity:
            return .held
        case .queued, .waiting, .uploading, .blocked:
            return .waiting
        }
    }
}

/// Whether the signals followed were all delivered or ended before a deadline.
nonisolated package enum SignalsSent: Sendable, Equatable {
    /// None is followed any more.
    case sent
    /// This many were still on their way at the deadline; they stay in the account's outbox for its next owner.
    case unsent(Int)
}

/// One signal being followed.
nonisolated private struct PendingSignal: Sendable {
    /// Its call.
    let call: CallKey
    /// Its send's transaction.
    let transaction: TransactionId
    /// Where its progress goes.
    let reporter: CallSignalReporter
    /// What has been reported.
    var stage: SignalStage
}

/// What has been reported of a signal.
nonisolated private enum SignalStage: Sendable, Equatable {
    /// Nothing: the send is recorded.
    case recorded
    /// Its first transmit attempt.
    case transmitting
}

/// Where a send stands in the store.
nonisolated private enum SendState: Sendable, Equatable {
    /// Not imported yet, queued, waiting for a prerequisite, or blocked for a reason other than an identity.
    case waiting
    /// Its request is in flight.
    case transmitting
    /// The homeserver accepted it as this event.
    case delivered(EventId)
    /// It failed for good: the server refused it, or never answered it.
    case failed(CallSignalFailure)
    /// The trust policy holds it until the user confirms a changed identity, which a call cannot wait for.
    case held
}

/// The phase of a send's `outgoing` row with its event once sent.
nonisolated private enum OutgoingPhaseQuery: StoreQuery {
    /// By transaction ID.
    case byTransaction

    /// The transaction ID.
    typealias Bindings = String
    /// The phase and event.
    typealias Row = OutgoingPhaseRow

    /// The SQL.
    var sql: StaticString { "SELECT phase, event_nid, failure FROM outgoing WHERE txn_id = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The event the store linked to a transaction it reconciled.
nonisolated private enum LinkedEventQuery: StoreQuery {
    /// By transaction ID.
    case byTransaction

    /// The transaction ID.
    typealias Bindings = String
    /// The event.
    typealias Row = EventNid

    /// The SQL.
    var sql: StaticString { "SELECT event_nid FROM event_txn WHERE txn_id = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A send's phase and its event once sent.
nonisolated private struct OutgoingPhaseRow: SQLRowDecodable, Sendable {
    /// The phase.
    let phase: SendPhase
    /// The event, once sent.
    let event: EventNid?
    /// How a failed send failed, for the call: the server's refusal (a rejection with a code, a limit, the user no
    /// longer a member, an encryption Fabric cannot do), or a send the server never answered or this Mac never got out.
    let failure: CallSignalFailure
    /// Whether a blocked send is held by the trust policy, for a changed identity the user has not confirmed.
    let heldForIdentity: Bool

    /// Decodes `phase, event_nid, failure`; an unknown phase code is a corrupt row.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        guard let phase = SendPhase(rawValue: try row.int64(0)) else {
            throw row.failure(0, .outOfRange)
        }
        self.phase = phase
        let detail = try row.optionalText(2)
        failure = Self.callFailure(of: detail)
        heldForIdentity = phase == .blocked && Self.block(of: detail) == .trustPolicy
        guard let value = try row.optionalInt64(1) else {
            event = nil
            return
        }
        do {
            event = try EventNid(value)
        } catch {
            throw row.failure(1, .outOfRange)
        }
    }

    /// A blocked send's stored block; nil when it does not decode.
    private static func block(of detail: String?) -> SendBlock? {
        guard let detail, let document = try? JSONDocument.parse(Array(detail.utf8)) else {
            return nil
        }
        return try? SendBlock(json: document.root)
    }

    /// The call's reading of a failed send's stored detail; one that does not decode reads as unanswered, the wording
    /// that claims nothing of the server.
    private static func callFailure(of detail: String?) -> CallSignalFailure {
        guard let detail, let document = try? JSONDocument.parse(Array(detail.utf8)),
            let failure = try? SendFailure(json: document.root)
        else {
            return .unanswered
        }
        switch failure {
        case .rejected, .userLimited, .resourceLimited, .notJoined, .encryptionUnsupported: return .refused
        case .noAnswer, .serverNotAnswering, .identityUnconfirmed, .attachmentUnreadable, .targetGone, .localFault, .keptUnencrypted, .couldNotEncrypt:
            // Kept unencrypted after a failed change, or refused in clear by the last check: nothing left this Mac.
            return .unanswered
        }
    }
}

/// The persisted codes of `outgoing.phase` (DC 12.3 `OutgoingPhase`).
nonisolated private enum SendPhase: Int64, Sendable {
    /// Waiting for its turn.
    case queued = 1
    /// Waiting for a prerequisite.
    case waiting = 2
    /// Uploading media.
    case uploading = 3
    /// Its request is in flight.
    case sending = 4
    /// Sent; awaiting placement.
    case sent = 5
    /// Needs the user.
    case blocked = 6
    /// Definitive failure.
    case failed = 7
}

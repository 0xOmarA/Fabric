package import FabricAPI
package import FabricCore
package import FabricE2EE
package import FabricStore
package import FabricWork

/// Everything a sync engine is built from (DC 6.3 `SyncEngine.init`): the account's writer, which proves ownership
/// (backbone 3.4), its readers, the coordinator, EI's ingest and verification flows, the intent kinds the applier
/// creates work through, the role, the clocks and the observer of activity and liveness.
///
/// ```swift
/// let parts = SyncEngineParts(store: location, writer: writer, readers: readers, sender: coordinator, bytes: board,
///                             crypto: ingest, verification: flows, kinds: kinds, user: me, role: .app, time: time,
///                             observer: watchdog)
/// ```
package struct SyncEngineParts: Sendable {
    /// The store, for its spill file.
    package let store: StoreLocation
    /// The fenced writer.
    package let writer: FencedWriter
    /// Reader snapshots: every request reads the position from the store, never from memory (backbone 2.6).
    package let readers: ReaderPool
    /// The coordinator's sync lane.
    package let sender: any RequestSender
    /// The coordinator's received byte counts per request trace (backbone 6.4).
    package let bytes: any ResponseByteSource
    /// EI's ingest.
    package let crypto: CryptoIngest
    /// EI's verification flows, which take the batch's in-room verification events (EI 1.24).
    package let verification: VerificationService
    /// The intent kinds: repairs, refreshes, sender lookups and EI's kinds are created through them.
    package let kinds: IntentKindRegistry
    /// The account's user.
    package let user: UserId
    /// The role: its live filter and `set_presence`.
    package let role: SyncRole
    /// Whether the person is at the Mac, which turns the app's `online` into `unavailable` once they are idle.
    package let attendance: SyncAttendance
    /// The clocks of backoff and request timing (backbone 3.7).
    package let time: TimeSource
    /// Where activity, progress, health and freshness go.
    package let observer: any SyncObserver
    /// The commit context of each unit's transaction (attention facts in the app, none in the agent).
    package let contexts: CommitContextSource
    /// Where typing and presence go: they are kept in memory, never written (DC 6.4 "Ephemeral").
    package let ephemeral: EphemeralState
    /// Backoff jitter (backbone 4.6).
    package let jitter: SyncJitter
    /// The assertion held while a response is applied, so the agent is not napped inside a batch (PN 1.2.4).
    package let activity: any ActivityAssertions
    /// Stamps receipts with the machine's clock, so an owner change keeps the observation window (`MachineReceipt`).
    package let machine: MachineClock
    /// How rooms absent from a continuity loss's skeleton are settled (DC 6.8; a guest reads its own member state, DC 9.10).
    package let absentRooms: AbsentRoomReconciliation
    /// How an accepted direct invite the stream delivers stays direct (DC 9.5; a guest holds it, DC 9.10).
    package let directAcceptance: DirectAcceptance
    /// The bounds of one transaction of a response or a bootstrap chunk (backbone 2.1); `standard` in production.
    package let budget: SegmentBudget
    /// The size above which a bootstrap chunk's body goes to `staging/spill/bootstrap.json` before its units read it
    /// (backbone 2.1, DC 6.5); `standard` in production.
    package let bootstrapSpill: SpillThreshold
    /// The long poll's server timeout (DC 6.3 step 2); `standard` in production.
    package let timing: SyncTiming
    /// Where the engine's per-unit log lines go (backbone 7.1); the unified log in production.
    package let log: SyncLogSink
    /// The process's census, where each response's cursor meters the to-device events it holds (backbone 6.4).
    package let census: ResourceCensus

    /// Parts from their values; `attendance` reads the person as always at the Mac unless the composition passes its input
    /// idle source; `activity` holds nothing unless the role's composition root asks for assertions, and
    /// `machine` stamps nothing unless it passes the machine's clock (every receipt of another engine instance then
    /// starts an `unobserved` window). `budget`, `bootstrapSpill`, `timing` and `log` are the production values unless a
    /// test lowers a bound to exercise it with a handful of events or kilobytes, or records the log lines.
    package init(
        store: StoreLocation, writer: FencedWriter, readers: ReaderPool, sender: any RequestSender, bytes: any ResponseByteSource,
        crypto: CryptoIngest, verification: VerificationService, kinds: IntentKindRegistry, user: UserId, role: SyncRole, time: TimeSource, observer: any SyncObserver,
        contexts: CommitContextSource = .withoutAttention, ephemeral: EphemeralState = EphemeralState(), jitter: SyncJitter = .random,
        activity: any ActivityAssertions = NoActivityAssertions(), machine: MachineClock = .unavailable,
        absentRooms: AbsentRoomReconciliation = .joinedRoomsList, directAcceptance: DirectAcceptance = .listedInAccountData,
        budget: SegmentBudget = .standard, bootstrapSpill: SpillThreshold = .standard, timing: SyncTiming = .standard,
        log: SyncLogSink = .unified, census: ResourceCensus = .standalone(), attendance: SyncAttendance = .alwaysPresent
    ) {
        self.census = census
        self.attendance = attendance
        self.store = store
        self.writer = writer
        self.readers = readers
        self.sender = sender
        self.bytes = bytes
        self.crypto = crypto
        self.verification = verification
        self.kinds = kinds
        self.user = user
        self.role = role
        self.time = time
        self.observer = observer
        self.contexts = contexts
        self.ephemeral = ephemeral
        self.jitter = jitter
        self.activity = activity
        self.machine = machine
        self.absentRooms = absentRooms
        self.directAcceptance = directAcceptance
        self.budget = budget
        self.bootstrapSpill = bootstrapSpill
        self.timing = timing
        self.log = log
    }
}

extension SyncEngineParts {
    /// The context of a transaction beginning now, on the injected continuous clock, that applies a response received
    /// at `receivedAt`.
    func context(receivedAt: ContinuousClock.Instant) -> CommitContext {
        contexts.context(now: time.continuousNow, receivedAt: receivedAt)
    }

    /// The context of a transaction beginning now that applies no response (a job of the engine): both instants are
    /// the injected continuous clock's reading.
    func currentContext() -> CommitContext {
        let now = time.continuousNow
        return contexts.context(now: now, receivedAt: now)
    }
}

/// The coordinator's received byte counts by request trace (declared here so FabricSync needs nothing above FabricAPI;
/// the runtime adapts FabricNet's `TransferProgressBoard`, backbone 6.4).
///
/// The engine hands the totals to its own sink rather than reading a stream the source made, so the wait for the next
/// total is whatever wait the source's totals arrive on (backbone 3.7, CR-W13-37): a tracked wait once the
/// coordinator's board is tracked, none at all for a source with nothing to report.
package protocol ResponseByteSource: Sendable {
    /// Hands each running total of response bytes received by requests carrying `trace` to `receive`, newest only,
    /// until the totals end (the request completed) or the calling task is cancelled.
    func forwardReceivedBytes(of trace: TraceID, to receive: @Sendable (Int) -> Void) async
    /// Whether the request carrying `trace` has received a response byte now (its head or body bytes), asked when a
    /// yield arrives: the published totals are rate-limited body counts that a yield can outrun.
    func hasResponseBytes(of trace: TraceID) async -> Bool
}

/// A byte source that never reports bytes: a request then counts as byte-less until it completes.
package struct NoResponseBytes: ResponseByteSource {
    /// The source.
    package init() {}

    /// Returns at once: there are no totals.
    package func forwardReceivedBytes(of trace: TraceID, to receive: @Sendable (Int) -> Void) async {}

    /// Never.
    package func hasResponseBytes(of trace: TraceID) async -> Bool {
        false
    }
}

/// The attention facts of each unit's transaction, supplied by the runtime (backbone 2.3): the app's facts refreshed at
/// `BEGIN`, none in the agent.
///
/// The source never reads a clock: the engine reads `now` from its injected `TimeSource` at `BEGIN` and the receipt
/// instant comes from the coordinator's process clock, so every instant of a sync transaction is on the clock a host
/// or a test drives (backbone 3.7, CR-W6-4).
package struct CommitContextSource: Sendable {
    /// The facts of a transaction beginning at an instant.
    private let facts: @Sendable (ContinuousClock.Instant) -> AttentionFacts

    /// A source over the runtime's provider of facts at an instant.
    package init(_ facts: @escaping @Sendable (ContinuousClock.Instant) -> AttentionFacts) {
        self.facts = facts
    }

    /// No attention facts.
    package static let withoutAttention = CommitContextSource { _ in .none }

    /// The context of a transaction beginning at `now` that applies a response received at `receivedAt`.
    func context(now: ContinuousClock.Instant, receivedAt: ContinuousClock.Instant) -> CommitContext {
        CommitContext(attention: facts(now), now: now, receivedAt: receivedAt)
    }
}

/// The source of backoff jitter (backbone 4.6); tests fix it so delays are exact.
package struct SyncJitter: Sendable {
    /// Draws one factor.
    private let draw: @Sendable () -> Jitter

    /// A source over a drawing function.
    package init(_ draw: @escaping @Sendable () -> Jitter) {
        self.draw = draw
    }

    /// Uniform in (0, 1], the production source.
    package static let random = SyncJitter { Jitter.random() }

    /// Always 1: the full backoff delay.
    package static let none = SyncJitter { Jitter.none }

    /// The next factor; the account runtime draws the intent engine's factors from the same source.
    package func next() -> Jitter {
        draw()
    }
}

/// Whether the person is at the Mac now, as the app's `/sync` tells the server (`presence.md` "Idle timeout": "Clients
/// can manually set a user's presence to `unavailable`"; `sync.yaml` `set_presence`): present while the last keyboard,
/// pointer or trackpad input anywhere in the session is newer than `idleAfter`, idle from then on. The threshold is the
/// spec's own example of a server's idle timeout, five minutes, so the app and a server that times users out agree.
///
/// ```swift
/// let attendance = SyncAttendance(input: SystemInputIdle())
/// attendance.isIdle   // false within five minutes of the last input
/// ```
package struct SyncAttendance: Sendable {
    /// The time since the last input in the session.
    private let input: any InputIdleSource
    /// How long without input makes the person idle.
    package let idleAfter: Duration

    /// The spec's example idle timeout: five minutes.
    package static let standardIdleAfter: Duration = .seconds(300)

    /// Attendance read from `input`, idle after `idleAfter` without input.
    package init(input: any InputIdleSource, idleAfter: Duration = Self.standardIdleAfter) {
        self.input = input
        self.idleAfter = idleAfter
    }

    /// A person who is always at the Mac: parts whose test is not about idleness.
    package static let alwaysPresent = SyncAttendance(input: NoIdleTime(), idleAfter: .seconds(86_400 * 365))

    /// Whether the person has been away from the Mac's input for `idleAfter` or longer, read now.
    package var isIdle: Bool {
        input.idleNow() >= idleAfter
    }
}

/// Input happening now, always.
private struct NoIdleTime: InputIdleSource {
    /// No idle time.
    func idleNow() -> Duration {
        .zero
    }
}

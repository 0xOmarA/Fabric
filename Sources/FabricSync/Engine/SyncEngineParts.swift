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
///                             crypto: ingest, verification: flows, kinds: kinds, user: me, role: .app, time: .system,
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

    /// Parts from their values; `activity` holds nothing unless the role's composition root asks for assertions, and
    /// `machine` stamps nothing unless it passes the machine's clock (every receipt of another engine instance then
    /// starts an `unobserved` window).
    package init(
        store: StoreLocation, writer: FencedWriter, readers: ReaderPool, sender: any RequestSender, bytes: any ResponseByteSource,
        crypto: CryptoIngest, verification: VerificationService, kinds: IntentKindRegistry, user: UserId, role: SyncRole, time: TimeSource, observer: any SyncObserver,
        contexts: CommitContextSource = .withoutAttention, ephemeral: EphemeralState = EphemeralState(), jitter: SyncJitter = .random,
        activity: any ActivityAssertions = NoActivityAssertions(), machine: MachineClock = .unavailable,
        absentRooms: AbsentRoomReconciliation = .joinedRoomsList, directAcceptance: DirectAcceptance = .listedInAccountData
    ) {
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
package protocol ResponseByteSource: Sendable {
    /// The running totals of response bytes received by requests carrying `trace`, newest only.
    func receivedBytes(of trace: TraceID) -> AsyncStream<Int>
    /// Whether the request carrying `trace` has received a response byte now (its head or body bytes), asked when a
    /// yield arrives: the published totals are rate-limited body counts that a yield can outrun.
    func hasResponseBytes(of trace: TraceID) async -> Bool
}

/// A byte source that never reports bytes: a request then counts as byte-less until it completes.
package struct NoResponseBytes: ResponseByteSource {
    /// The source.
    package init() {}

    /// A stream that finishes at once.
    package func receivedBytes(of trace: TraceID) -> AsyncStream<Int> {
        AsyncStream { $0.finish() }
    }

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

/// Elapsed time and sleeps on an injected continuous clock (backbone 3.7): instants of an existential clock cannot
/// be compared directly, so the engine measures every instant as the duration since its own start.
struct SyncClock: Sendable {
    /// The duration since this clock was made.
    let elapsed: @Sendable () -> Duration
    /// Sleeps for a duration; throws when the task is cancelled.
    let sleep: @Sendable (Duration) async throws(CancellationError) -> Void

    /// A clock over `clock`, starting now.
    init(_ clock: any Clock<Duration>) {
        self = Self.opened(clock)
    }

    /// Builds the closures over the concrete clock type; any error a clock's sleep throws ends the wait as a
    /// cancellation, since every caller stops waiting either way.
    private static func opened<Concrete: Clock<Duration>>(_ clock: Concrete) -> SyncClock {
        let start = clock.now
        return SyncClock(
            elapsed: { start.duration(to: clock.now) },
            sleep: { duration throws(CancellationError) in
                do {
                    try await clock.sleep(until: clock.now.advanced(by: duration), tolerance: nil)
                } catch {
                    throw CancellationError()
                }
            })
    }

    /// A clock from its closures.
    private init(elapsed: @escaping @Sendable () -> Duration, sleep: @escaping @Sendable (Duration) async throws(CancellationError) -> Void) {
        self.elapsed = elapsed
        self.sleep = sleep
    }
}

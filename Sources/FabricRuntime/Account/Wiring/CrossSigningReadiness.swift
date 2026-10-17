internal import FabricAccount
internal import FabricCore
package import FabricE2EE
package import FabricStore
package import FabricWork

/// Where this device's cross-signing stands for EI 1.12's `crossSigningReady` item, read from the stored own keys.
///
/// It reads only what the item needs: whether the own device list was ever queried, whether the own query listed a
/// master key at all, and whether this device is verified by a master key this account trusts. A listed master key
/// that is invalid (wrong user or usage) or whose stored key does not parse is still a published identity: the trust
/// graph reads it as no identity for trust (`TrustGraph.ownMaster`), but a silent bootstrap over it would try to
/// replace the account's published keys, so it reads as `needsUser` here (EI 1.28: the silent bootstrap is only for
/// an account with no master key). Secret storage, which `OwnIdentityState` also waits on, does not decide whether a
/// silent bootstrap may run, so it is not read here.
enum OwnCrossSigning: Sendable, Equatable, CaseIterable {
    /// The own keys were never queried: nothing is known about the identity yet.
    case unknown
    /// The own query listed no master key: the bootstrap runs silently (EI 1.28).
    case noIdentity
    /// This device is cross-signed by a master key this account trusts.
    case verified
    /// A master key is published (readable or not) that has not verified this device: the user verifies, resets or
    /// defers.
    case needsUser

    /// The standing of `own`'s account in `source` (the owner's transaction or a reader snapshot).
    static func standing<Source: TrustSource & ~Copyable>(of own: OwnDevice, in source: borrowing Source) throws(StoreFailure) -> OwnCrossSigning {
        guard case .interned(let nid) = try source.lookup(own.user), case .found(let tracked) = try TrackedUserStore.user(nid, in: source),
            tracked.listState != .neverQueried
        else {
            return .unknown
        }
        guard case .found = try CrossSigningKeys.key(.master, of: nid, in: source) else {
            return .noIdentity
        }
        if case .verified = try TrustGraph.deviceTrust(of: own.user, device: own.device, own: own, in: source) {
            return .verified
        }
        return .needsUser
    }
}

/// Starts the silent cross-signing bootstrap once the own keys show that the account has no identity (EI 1.12, 1.28).
///
/// The checklist is evaluated in the acquisition's first transaction, but on a new account the own `/keys/query` has
/// not run yet then, so whether an identity exists is unknown and the bootstrap cannot start. This loop reads the own
/// cross-signing and the item after each commit that changes trust inputs (an own key query applied) or account data,
/// and writes only when there is something to record: while no identity is published and no bootstrap runs it
/// evaluates the `crossSigningReady` item (which starts the bootstrap), and once this device reads back as verified it
/// evaluates the item a last time, which marks it done. Between the bootstrap's publication and the own keys' next
/// query this device is not yet verified locally, so the loop keeps watching while its bootstrap runs or has
/// succeeded, and never evaluates then: a stale own query that still reads "no master key" after the bootstrap
/// succeeded must not start a second one, which would try to replace the identity just published. An identity this
/// loop did not create that has not verified this device is the user's to answer, so the loop ends there without
/// writing, and the next acquisition evaluates the item again. A bootstrap that ended otherwise (superseded,
/// cancelled at its prompt, or its row gone) is not restarted by this loop either: the checklist retries it at the
/// next acquisition (EI 1.12), not at every later trust commit. Reading first keeps the loop from adding a commit to
/// every trust commit. It evaluates only this item, so no other item's work restarts. Both roles run it: the
/// bootstrap needs no interactive authentication on an account without an identity.
package struct CrossSigningReadinessLoop: SupervisedLoop {
    /// `crossSigningReadiness`.
    package static let name = LoopName("crossSigningReadiness")

    /// The commits that may move the item.
    private static let interest: Set<InputKind> = [.trust, .accountData]

    /// The lease's writer.
    private let writer: FencedWriter
    /// The lease's readers.
    private let readers: ReaderPool
    /// The writer's change feed.
    private let feed: ChangeFeed
    /// This device.
    private let own: OwnDevice
    /// Starts the identity operation.
    private let operations: IdentityOperations
    /// The commit context of each evaluation.
    private let context: @Sendable () -> CommitContext

    /// A loop over the lease's writer, readers and feed for `own`'s account.
    package init(
        writer: FencedWriter, readers: ReaderPool, feed: ChangeFeed, own: OwnDevice, kinds: IntentKindRegistry,
        context: @escaping @Sendable () -> CommitContext
    ) {
        self.writer = writer
        self.readers = readers
        self.feed = feed
        self.own = own
        operations = IdentityOperations(kinds: kinds)
        self.context = context
    }

    /// Looks once (a commit may have landed since the acquisition's evaluation), then after each relevant commit,
    /// until the bootstrap needs nothing more from this lease.
    package func run(liveness: LivenessReporter) async throws(LoopExit) {
        let subscription = feed.subscribe(Self.interest)
        guard case .watching = try await step() else {
            return
        }
        liveness.progressed()
        for await _ in subscription.wakeups {
            _ = subscription.drain()
            guard case .watching = try await step() else {
                return
            }
            liveness.progressed()
        }
    }

    /// Reads the own cross-signing and the item, and evaluates the item when that records something.
    private func step() async throws(LoopExit) -> LoopProgress {
        let own = own
        let reading: ReadinessReading
        do {
            reading = try await readers.read { snapshot throws(StoreFailure) in
                ReadinessReading(standing: try OwnCrossSigning.standing(of: own, in: snapshot), item: try BootstrapRecord.of(in: snapshot))
            }.value
        } catch {
            throw LoopExit(error)
        }
        switch Self.decision(item: reading.item, standing: reading.standing) {
        case .watch:
            return .watching
        case .evaluateAndWatch:
            try await evaluate()
            return .watching
        case .evaluateAndFinish:
            try await evaluate()
            return .finished
        case .finish:
            return .finished
        }
    }

    /// EI 1.12's table for one reading: only a pending item without a recorded bootstrap over an account with no master
    /// key starts one, and a device read back as verified marks the item done.
    static func decision(item: BootstrapRecord, standing: OwnCrossSigning) -> ReadinessDecision {
        switch (item, standing) {
        case (.settled, _):
            .finish
        case (_, .unknown), (.bootstrapRunning, .noIdentity), (.bootstrapRunning, .needsUser), (.bootstrapSucceeded, .noIdentity),
            (.bootstrapSucceeded, .needsUser):
            .watch
        case (.noBootstrap, .noIdentity):
            .evaluateAndWatch
        case (_, .verified):
            .evaluateAndFinish
        case (.noBootstrap, .needsUser), (.bootstrapEnded, .noIdentity), (.bootstrapEnded, .needsUser):
            .finish
        }
    }

    /// One evaluation of the item in a fenced transaction.
    private func evaluate() async throws(LoopExit) {
        let drivers = BootstrapDrivers([CrossSigningDriver(own: own, operations: operations, material: .generate())])
        do {
            _ = try await writer.write(.job(Self.job, TraceID.random()), context: context()) { txn throws(StoreFailure) in
                try DeviceBootstrap.evaluate(with: drivers, in: &txn)
            }
        } catch {
            throw LoopExit(error)
        }
    }

    /// The origin of the evaluations.
    private static let job = JobName("runtime.crossSigningReadiness")
}

/// What one read found: the own cross-signing and the item's record.
private struct ReadinessReading: Sendable {
    /// The own cross-signing.
    let standing: OwnCrossSigning
    /// The `crossSigningReady` row.
    let item: BootstrapRecord
}

/// What the loop does after one reading.
enum ReadinessDecision: Sendable, Equatable {
    /// Nothing now; read again after the next relevant commit.
    case watch
    /// Evaluate the item (which starts the bootstrap), then keep watching.
    case evaluateAndWatch
    /// Evaluate the item (which marks it done), then end.
    case evaluateAndFinish
    /// End without writing: nothing more for this lease.
    case finish
}

/// The `crossSigningReady` row as the loop needs it: settled, or pending with the bootstrap it recorded.
enum BootstrapRecord: Sendable, CaseIterable {
    /// Done or declined.
    case settled
    /// Pending; the recorded bootstrap is still running (or compensating).
    case bootstrapRunning
    /// Pending; the recorded bootstrap ended `succeeded`, and this device reads back as verified once the own keys
    /// are queried again.
    case bootstrapSucceeded
    /// Pending; the recorded bootstrap ended otherwise (superseded, a precondition that did not hold), or its journal
    /// row is gone (cancelled at its prompt, dismissed).
    case bootstrapEnded
    /// Pending without a recorded bootstrap (never started, or the user's prompt was recorded instead).
    case noBootstrap

    /// The record in `snapshot`.
    static func of(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> BootstrapRecord {
        guard let row = try DeviceBootstrap.rows(in: snapshot).first(where: { $0.item == .crossSigningReady }) else {
            return .noBootstrap
        }
        switch row.state {
        case .done, .declined: return .settled
        case .pending: break
        }
        guard case .running(let operation) = row.work else {
            return .noBootstrap
        }
        switch try IdentityOperations.status(of: operation, in: snapshot) {
        case .running, .compensating: return .bootstrapRunning
        case .ended(.succeeded): return .bootstrapSucceeded
        case .ended, .unknown: return .bootstrapEnded
        }
    }
}

/// Whether the loop keeps watching the own cross-signing.
private enum LoopProgress {
    /// The own keys are unknown or no identity is published yet.
    case watching
    /// Nothing more for this lease: the item is done, or the user answers it.
    case finished
}

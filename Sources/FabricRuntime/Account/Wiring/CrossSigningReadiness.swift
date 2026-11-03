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

/// Whether this device's keys are published, which the silent bootstrap waits for (EI 1.12: `deviceKeysPublished` comes
/// before `crossSigningReady`'s work). A server holds no keys of a device before the upload that carries them and
/// refuses a signature of it, so a bootstrap started earlier would publish an identity it cannot sign this device with.
enum OwnDeviceKeys: Sendable, Equatable, CaseIterable {
    /// `olm_account.device_keys_state` is `published`.
    case published
    /// Not yet (unpublished or uploading), or the store holds no Olm account.
    case unpublished

    /// The standing in `source` (the owner's transaction or a reader snapshot).
    static func standing<Source: CryptoStateSource & ~Copyable>(in source: borrowing Source) throws(StoreFailure) -> OwnDeviceKeys {
        switch try OlmAccountStore.deviceKeysState(in: source) {
        case .found(.published): .published
        case .found(.unpublished), .found(.uploading), .confirmedAbsent: .unpublished
        }
    }
}

/// Starts the silent cross-signing bootstrap once the own keys show that the account has no identity and this device's
/// keys are published (EI 1.12, 1.28), and re-checks `heldVerificationsSigned` after every trust commit once
/// `crossSigningReady` is settled, even when it is done (PLAN W12.5).
///
/// The checklist is evaluated in the acquisition's first transaction, but on a new account the own `/keys/query` and
/// the key upload have not run yet then, so whether an identity exists is unknown and the bootstrap cannot start. This
/// loop reads the own cross-signing, this device's key publication and the items after each commit that changes trust
/// inputs (an own or peer key query applied, a pin, a private key stored, the key upload's record) or account data, and
/// writes only when there is something to record. For `crossSigningReady`: while no identity is published, no bootstrap
/// runs and this device's keys are published it evaluates the item (which starts the bootstrap), and once this device
/// reads back as verified it evaluates the item a last time, which marks it done. While the keys are unpublished it
/// only watches: the bootstrap never takes `.serial(.accountSecurity)` or publishes an identity before the server holds
/// the keys its device signature covers, and an upload that fails for good leaves the account with no identity, which
/// the next acquisition's upload and evaluation retry. Between the bootstrap's publication and the own keys' next query
/// this device is not yet verified locally, so it keeps watching while its bootstrap runs or has succeeded, and never
/// evaluates then: a stale own query that still reads "no master key" after the bootstrap succeeded must not start a
/// second one. An identity this loop did not create that has not verified this
/// device is the user's to answer, and a bootstrap that ended otherwise is retried by the next acquisition's
/// evaluation, not by this loop.
///
/// For `heldVerificationsSigned`, once `crossSigningReady` is done or declined (also in the pass that marks it done): a
/// pending item whose condition holds is evaluated (done); a pending item with unsigned pins and no live upload is
/// evaluated (its uploads start); a done item whose condition no longer holds (a verification made before this device
/// held the user-signing key, a salvaged pin, an identity reset's new key) returns to `pending` and is evaluated in the
/// same transaction. A pin whose signature the server refused counts as handled until one of its two keys changes, so
/// the frequent trust commits never start a new upload for it. Reading first keeps the loop from adding a commit to
/// every trust commit. Both roles run it in member owners.
package struct CrossSigningReadinessLoop: SupervisedLoop {
    /// `crossSigningReadiness`.
    package static let name = LoopName("crossSigningReadiness")

    /// The commits that may move the items.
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
    /// Creates the held pins' uploads.
    private let creator: IntentCreator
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
        creator = IntentCreator(kinds: kinds)
        self.context = context
    }

    /// Looks once (a commit may have landed since the acquisition's evaluation), then after each relevant commit, for the
    /// whole lease.
    package func run(liveness: LivenessReporter) async throws(LoopExit) {
        let subscription = feed.subscribe(Self.interest)
        try await step()
        liveness.progressed()
        for await _ in subscription.wakeups {
            _ = subscription.drain()
            try await step()
            liveness.progressed()
        }
    }

    /// Reads the own cross-signing and both items, and evaluates what that says to record.
    private func step() async throws(LoopExit) {
        let own = own
        let reading: ReadinessReading
        do {
            reading = try await readers.read { snapshot throws(StoreFailure) in
                ReadinessReading(
                    standing: try OwnCrossSigning.standing(of: own, in: snapshot), keys: try OwnDeviceKeys.standing(in: snapshot),
                    item: try BootstrapRecord.of(in: snapshot), held: try HeldRecord.of(own, in: snapshot))
            }.value
        } catch {
            throw LoopExit(error)
        }
        let cross = Self.decision(item: reading.item, standing: reading.standing, keys: reading.keys)
        let crossEvaluates: Bool =
            switch cross {
            case .evaluateAndWatch, .evaluateAndFinish: true
            case .watch, .finish: false
            }
        let settled: Bool =
            switch (reading.item, cross) {
            case (.settled, _), (_, .evaluateAndFinish): true
            default: false
            }
        let held = settled && Self.heldNeedsWrite(reading.held)
        guard crossEvaluates || held else {
            return
        }
        try await evaluate(cross: crossEvaluates, held: settled)
    }

    /// EI 1.12's table for one reading: only a pending item without a recorded bootstrap over an account with no master
    /// key starts one, once this device's keys are published, and a device read back as verified marks the item done.
    static func decision(item: BootstrapRecord, standing: OwnCrossSigning, keys: OwnDeviceKeys) -> ReadinessDecision {
        switch (item, standing) {
        case (.settled, _):
            .finish
        case (_, .unknown), (.bootstrapRunning, .noIdentity), (.bootstrapRunning, .needsUser), (.bootstrapSucceeded, .noIdentity),
            (.bootstrapSucceeded, .needsUser):
            .watch
        case (.noBootstrap, .noIdentity):
            switch keys {
            case .published: .evaluateAndWatch
            case .unpublished: .watch
            }
        case (_, .verified):
            .evaluateAndFinish
        case (.noBootstrap, .needsUser), (.bootstrapEnded, .noIdentity), (.bootstrapEnded, .needsUser):
            .finish
        }
    }

    /// Whether `heldVerificationsSigned` has something to record, once `crossSigningReady` is settled: a done item whose
    /// condition no longer holds, a pending one whose condition holds, or a pending one with unsigned pins and no live
    /// upload.
    static func heldNeedsWrite(_ held: HeldRecord) -> Bool {
        switch (held.state, held.standing, held.liveWork) {
        case (.declined, _, _): false
        case (.done, .signed, _): false
        case (.done, .keyNotHeld, _), (.done, .unsigned, _): true
        case (.pending, .signed, _): true
        case (.pending, .unsigned, false): true
        case (.pending, .unsigned, true), (.pending, .keyNotHeld, _): false
        }
    }

    /// One evaluation in a fenced transaction: `crossSigningReady` when `cross`, and `heldVerificationsSigned` when `held`
    /// (a done one whose condition no longer holds returns to `pending` first); in item order, so the pass that marks
    /// `crossSigningReady` done evaluates the held item after it.
    private func evaluate(cross: Bool, held: Bool) async throws(LoopExit) {
        let heldDriver = HeldVerificationsDriver(own: own, creator: creator)
        var drivers: [any BootstrapItemDriver] = []
        if cross {
            drivers.append(CrossSigningDriver(own: own, operations: operations, material: .generate()))
        }
        if held {
            drivers.append(heldDriver)
        }
        let checklist = BootstrapDrivers(drivers)
        do {
            _ = try await writer.write(.job(Self.job, TraceID.random()), context: context()) { txn throws(StoreFailure) in
                if held, let row = try DeviceBootstrap.rows(in: txn).first(where: { $0.item == .heldVerificationsSigned }), row.state == .done,
                    case .unmet = try heldDriver.condition(in: txn)
                {
                    try DeviceBootstrap.record(.heldVerificationsSigned, as: .pending, in: &txn)
                }
                _ = try DeviceBootstrap.evaluate(with: checklist, in: &txn)
            }
        } catch {
            throw LoopExit(error)
        }
    }

    /// The origin of the evaluations.
    private static let job = JobName("runtime.crossSigningReadiness")
}

/// What one read found: the own cross-signing, this device's key publication and the two items' records.
private struct ReadinessReading: Sendable {
    /// The own cross-signing.
    let standing: OwnCrossSigning
    /// This device's key publication.
    let keys: OwnDeviceKeys
    /// The `crossSigningReady` row.
    let item: BootstrapRecord
    /// The `heldVerificationsSigned` row and its condition.
    let held: HeldRecord
}

/// The `heldVerificationsSigned` row as the loop needs it: its state, whether its recorded upload is still live, and
/// where the verified pins stand.
struct HeldRecord: Sendable, Equatable {
    /// The row's state (`pending` for a store whose evaluation has not seeded it yet).
    let state: BootstrapState
    /// Whether the intent the row records is still live.
    let liveWork: Bool
    /// Where the verified pins stand.
    let standing: HeldSigningStanding

    /// The record in `snapshot`.
    static func of(_ own: OwnDevice, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> HeldRecord {
        let row = try DeviceBootstrap.rows(in: snapshot).first { $0.item == .heldVerificationsSigned }
        var live = false
        if case .running(let id)? = row?.work, case .found(let header) = try IntentRecords.header(of: id, in: snapshot) {
            switch header.state {
            case .pending, .awaitingObservation, .parked: live = true
            case .succeeded, .failed, .cancelled: live = false
            }
        }
        return HeldRecord(state: row?.state ?? .pending, liveWork: live, standing: try HeldVerifications.standing(of: own, in: snapshot))
    }
}

/// What the loop does with `crossSigningReady` after one reading.
enum ReadinessDecision: Sendable, Equatable {
    /// Nothing now; read again after the next relevant commit.
    case watch
    /// Evaluate the item (which starts the bootstrap, this device's keys being published).
    case evaluateAndWatch
    /// Evaluate the item (which marks it done); `heldVerificationsSigned` is checked in the same pass.
    case evaluateAndFinish
    /// Nothing more for this item in this lease: it is settled, or the user answers it.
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



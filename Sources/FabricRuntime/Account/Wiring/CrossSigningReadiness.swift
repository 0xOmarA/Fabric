internal import FabricAccount
internal import FabricCore
package import FabricE2EE
package import FabricStore
package import FabricWork

/// Where this device's cross-signing stands for EI 1.12's `crossSigningReady` item, read from the stored own keys.
///
/// It reads only what the item needs: whether the own device list was ever queried, whether a valid master key is
/// published, and whether this device is verified by it. Secret storage, which `OwnIdentityState` also waits on, does
/// not decide whether a silent bootstrap may run, so it is not read here.
enum OwnCrossSigning: Sendable, Equatable {
    /// The own keys were never queried: nothing is known about the identity yet.
    case unknown
    /// The own query found no master key: the bootstrap runs silently (EI 1.28).
    case noIdentity
    /// This device is cross-signed by a master key this account trusts.
    case verified
    /// An identity exists that has not verified this device: the user verifies or defers.
    case needsUser

    /// The standing of `own`'s account in `txn`.
    static func standing(of own: OwnDevice, in txn: borrowing WriteTransaction) throws(StoreFailure) -> OwnCrossSigning {
        guard case .interned(let nid) = try txn.lookup(own.user), case .found(let tracked) = try TrackedUserStore.user(nid, in: txn),
            tracked.listState != .neverQueried
        else {
            return .unknown
        }
        if case .noIdentity = try TrustGraph.ownMaster(of: own, in: txn) {
            return .noIdentity
        }
        if case .verified = try TrustGraph.deviceTrust(of: own.user, device: own.device, own: own, in: txn) {
            return .verified
        }
        return .needsUser
    }
}

/// Evaluates the `crossSigningReady` item again whenever the own keys or the account data change, for as long as the
/// item is pending (EI 1.12, 1.28).
///
/// The checklist is evaluated in the acquisition's first transaction, but on a new account the own `/keys/query` has
/// not run yet then, so whether an identity exists is unknown and the silent bootstrap cannot start. This loop gives
/// the item its next evaluation once a commit changes trust inputs (an own key query applied) or account data. It
/// keeps going while the own keys are unknown or the bootstrap runs, so the item is marked done when the bootstrap's
/// keys are read back, and ends once the item is done or declined or waits for the user with the identity known (the
/// next acquisition evaluates it again). It evaluates only this item, so no other item's work is restarted by these
/// commits. Both roles run it: the bootstrap needs no interactive authentication on an account without an identity.
package struct CrossSigningReadinessLoop: SupervisedLoop {
    /// `crossSigningReadiness`.
    package static let name = LoopName("crossSigningReadiness")

    /// The commits that may move the item.
    private static let interest: Set<InputKind> = [.trust, .accountData]

    /// The lease's writer.
    private let writer: FencedWriter
    /// The writer's change feed.
    private let feed: ChangeFeed
    /// This device.
    private let own: OwnDevice
    /// Starts the identity operation.
    private let operations: IdentityOperations
    /// The commit context of each evaluation.
    private let context: @Sendable () -> CommitContext

    /// A loop over the lease's writer and feed for `own`'s account.
    package init(
        writer: FencedWriter, feed: ChangeFeed, own: OwnDevice, kinds: IntentKindRegistry, context: @escaping @Sendable () -> CommitContext
    ) {
        self.writer = writer
        self.feed = feed
        self.own = own
        operations = IdentityOperations(kinds: kinds)
        self.context = context
    }

    /// Evaluates once (a commit may have landed since the acquisition's evaluation), then after each relevant commit,
    /// until the item is settled.
    package func run(liveness: LivenessReporter) async throws(LoopExit) {
        let subscription = feed.subscribe(Self.interest)
        guard case .pending = try await evaluate() else {
            return
        }
        liveness.progressed()
        for await _ in subscription.wakeups {
            _ = subscription.drain()
            guard case .pending = try await evaluate() else {
                return
            }
            liveness.progressed()
        }
    }

    /// One evaluation of the item in a fenced transaction.
    private func evaluate() async throws(LoopExit) -> ItemProgress {
        let own = own
        let drivers = BootstrapDrivers([CrossSigningDriver(own: own, operations: operations, material: .generate())])
        let evaluation: ReadinessEvaluation
        do {
            evaluation = try await writer.write(.job(Self.job, TraceID.random()), context: context()) { txn throws(StoreFailure) in
                let checklist = try DeviceBootstrap.evaluate(with: drivers, in: &txn)
                return ReadinessEvaluation(item: checklist[.crossSigningReady], standing: try OwnCrossSigning.standing(of: own, in: txn))
            }.value
        } catch {
            throw LoopExit(error)
        }
        switch (evaluation.item, evaluation.standing) {
        case (.inProgress, _), (.awaitingUser, .unknown): return .pending
        case (.done, _), (.declined, _), (.awaitingUser, .noIdentity), (.awaitingUser, .verified), (.awaitingUser, .needsUser),
            (.reportedElsewhere, _):
            return .settled
        }
    }

    /// The origin of the evaluations.
    private static let job = JobName("runtime.crossSigningReadiness")
}

/// One evaluation's result: the item's standing and the own cross-signing it was decided on.
private struct ReadinessEvaluation: Sendable {
    /// The item after the evaluation.
    let item: BootstrapStanding
    /// The own cross-signing in the same transaction.
    let standing: OwnCrossSigning
}

/// Whether the item still needs evaluations.
private enum ItemProgress {
    /// Done or declined.
    case settled
    /// Still pending.
    case pending
}

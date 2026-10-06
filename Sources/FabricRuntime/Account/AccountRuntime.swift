package import FabricAccount
package import FabricCore
internal import FabricE2EE
internal import FabricNotify
package import FabricStore
internal import FabricSync
package import FabricWork
internal import Synchronization
internal import os

/// The root of one owned account's task tree for one lease (backbone 6.4, 10.3; PN 1.3.5): built only from a
/// granted lease, it composes the account's owner components, runs them as supervised loops, and tears them down
/// in the order PN 1.3.2 fixes before the writer closes.
///
/// Start: the writer consumes the lease, pending schema steps run (each a fenced transaction, backbone 3.8), and the
/// first other fenced transaction runs EI's `IdentityGate.onAcquire(bootSession:)` (it acts only when the boot
/// session changed: outbound Megolm sessions retiring, the one-time-key counter jumped, `e2ee.confirmIdentity`
/// queued) together with the device bootstrap checklist (`identityGateConfirmed`, `deviceKeysPublished`). Then the
/// owner components are built: the custody mirror and the outbound custody, every kind, handler and job, the
/// reconciler (its inherited set fixed before the first batch), the ledger's and the verification flows' deadline
/// timers, the token refresher with its proactive timer, the inbox importer, the job drain, the watchdog, and in the
/// app role the bootstrap job.
///
/// Teardown (`requestTeardown`), in order: the sync engine's stop (a yield finishes a response that is receiving
/// bytes and cancels a request that has none; `terminating`, `loggingOut` and `fenced` cancel it), then at most 5 s
/// for an in-flight token refresh to commit (EI 1.10), then the reconciler's last pass bounded at 1 s (skipped for
/// `loggingOut` and a fenced writer, PN 1.8.5), then every other loop, then the custody mirror finishes its in-flight
/// Keychain write (EI 1.7), and only then the writer closes, releasing the lock or handing it to the logout
/// journal's wipe. Nothing about the release is recorded.
///
/// ```swift
/// let runtime = try await AccountRuntime.start(context: context, environment: environment, lease: lease, identity: identity)
/// let end = await runtime.run()                 // in the coordinator's task tree
/// runtime.requestTeardown(TeardownRequest(reason: .requested, lock: .release))
/// ```
package actor AccountRuntime {
    /// How long the teardown waits for an in-flight token refresh (EI 1.10).
    package static let refreshSettleBound: Duration = .seconds(5)

    /// The account.
    package nonisolated let account: AccountKey
    /// The generation of this lease.
    package nonisolated let generation: OwnershipGeneration
    /// The account's context.
    private let context: AccountContext
    /// The process's environment.
    private let environment: RuntimeEnvironment
    /// The composition.
    private let composition: AccountComposition
    /// The owner parts.
    private let owner: OwnerParts
    /// The requested teardown, once requested.
    private let teardown = TeardownBox()
    /// Woken when a teardown is requested.
    private let teardownRequested = WakeSignal()

    /// Builds the owner components over a granted lease (PN 1.3.2 `acquiring → owning`).
    package static func start(
        context: AccountContext, environment: RuntimeEnvironment, lease: consuming OwnershipLease, identity: BoundIdentity,
        conditions: ProcessConditions, crashLoop: CrashLoopTracking
    ) async throws(AccountStartFailure) -> AccountRuntime {
        let composition: AccountComposition
        do {
            composition = try AccountComposition(context: context)
        } catch {
            throw .composition(error)
        }
        let generation = lease.generation
        let feed = ChangeFeed()
        let writer: FencedWriter
        do {
            writer = try FencedWriter(store: context.store, lease: lease, registry: composition.registry, sealing: context.sealing, feed: feed)
        } catch {
            throw .store(error)
        }
        let owner: OwnerParts
        do {
            owner = try await OwnerParts.build(
                context: context, environment: environment, composition: composition, writer: writer, feed: feed, identity: identity,
                conditions: conditions, crashLoop: crashLoop)
        } catch {
            await writer.release()
            throw error
        }
        Log.ownership.notice(
            "owning account \(context.key.rawValue, privacy: .private(mask: .hash)) as \(context.role.processRole.rawValue, privacy: .public), generation \(generation.value, privacy: .public)")
        return AccountRuntime(context: context, environment: environment, composition: composition, owner: owner, generation: generation)
    }

    /// A runtime over built parts.
    private init(context: AccountContext, environment: RuntimeEnvironment, composition: AccountComposition, owner: OwnerParts, generation: OwnershipGeneration) {
        account = context.key
        self.context = context
        self.environment = environment
        self.composition = composition
        self.owner = owner
        self.generation = generation
    }

    /// The lease's writer (tests and the coordinator's diagnostics read through it).
    package nonisolated var writer: FencedWriter {
        owner.writer
    }

    /// The lease's readers.
    package nonisolated var readers: ReaderPool {
        owner.readers
    }

    /// The lease's change feed.
    package nonisolated var feed: ChangeFeed {
        owner.feed
    }

    /// The lease's watchdog.
    package nonisolated var watchdog: DeliveryWatchdog {
        owner.watchdog
    }

    /// The account's inbox submitter.
    package nonisolated var submitter: InboxCommandSubmitter {
        owner.submitter
    }

    /// The registered intent kinds.
    package nonisolated var kinds: IntentKindRegistry {
        owner.assembly.kinds
    }

    /// Asks the importer to run (another process submitted a command).
    package nonisolated func commandsSubmitted() {
        owner.importWakeups.publish(())
    }

    /// Wakes the drain and the importer (the 5-minute safety pass, backbone 2.5).
    package nonisolated func safetyPass() {
        owner.drainWakeups.publish(())
        owner.importWakeups.publish(())
    }

    /// Hands a system event to the lease's components (PN 1.3.6): the watchdog's path, the reconciler's wake, the
    /// custody mirror's retry and the proactive refresh timer's moments.
    package nonisolated func systemEvent(_ event: SystemEvent) async {
        await owner.systemEvent(event)
    }

    /// The UI role was activated: the reconciler passes at once (PN 1.8.3).
    package nonisolated func activated() {
        owner.reconciler.wake(.activation)
    }

    /// Requests the teardown; the first request wins, except that `loggingOut` and `fenced` replace a weaker one,
    /// and a wipe hand-over replaces a release (a logout that arrives while a yield runs takes the lock).
    package nonisolated func requestTeardown(_ request: TeardownRequest) {
        let applied = teardown.state.withLock { current -> Bool in
            guard let existing = current else {
                current = request
                return true
            }
            let stronger = request.reason.strength > existing.reason.strength
            let handOver = request.lock == .handOverForWipe && existing.lock == .release
            guard stronger || handOver else {
                return false
            }
            current = TeardownRequest(reason: stronger ? request.reason : existing.reason, lock: handOver ? request.lock : existing.lock)
            return true
        }
        if applied {
            if let current = teardown.current {
                owner.stop.request(current.reason.syncStop)
            }
            teardownRequested.notify()
        }
    }

    /// Runs the owner loops until a teardown is requested or the writer is fenced, then tears down in order and
    /// returns how the lease ended.
    package func run() async -> AccountRunEnd {
        let owner = owner
        let reconcilerStop = WakeSignal()
        let othersStop = WakeSignal()
        let teardownSignal = teardownRequested
        let supervisor = LoopSupervisor(account: account, board: environment.board, time: environment.time)
        let fence = FenceFlag()
        return await withTaskGroup(of: LoopEnd.self) { group in
            group.addTask {
                await teardownSignal.wait(since: 0)
                return .teardownRequested
            }
            group.addTask {
                do {
                    try await supervisor.supervise(restarts: owner.watchdog) { liveness in owner.syncLoop(liveness) }
                } catch {
                    fence.mark()
                }
                return .syncEnded
            }
            group.addTask {
                let end = await Self.until(reconcilerStop) {
                    do {
                        try await supervisor.supervise { _ in ReconcilerLoop(reconciler: owner.reconciler) }
                        return .stopped
                    } catch {
                        return .fenced
                    }
                }
                if end == .fenced {
                    fence.mark()
                }
                return .reconcilerEnded
            }
            for loop in owner.otherLoops(supervisor: supervisor) {
                group.addTask { await Self.until(othersStop, loop) }
            }
            let teardown = teardown
            for helper in owner.helpers(teardown: { [self] request in requestTeardown(request) }, requested: { teardown.current }) {
                group.addTask {
                    await Self.until(othersStop) {
                        await helper()
                        return .stopped
                    }
                }
            }
            var syncEnded = false
            var reconcilerEnded = false
            while let end = await group.next() {
                switch end {
                case .teardownRequested:
                    break
                case .fenced:
                    fence.mark()
                    requestTeardown(TeardownRequest(reason: .fenced, lock: .release))
                    continue
                case .syncEnded:
                    syncEnded = true
                    if fence.isFenced {
                        requestTeardown(TeardownRequest(reason: .fenced, lock: .release))
                    }
                    continue
                case .stopped:
                    continue
                case .reconcilerEnded:
                    reconcilerEnded = true
                    continue
                }
                break
            }
            let request = teardown.current ?? TeardownRequest(reason: .terminating, lock: .release)
            await notice(.yielding(request.reason))
            if request.reason == .requested {
                _ = await environment.network.control.cancelByteLessSync(of: account)
            }
            while !syncEnded, let end = await group.next() {
                switch end {
                case .syncEnded: syncEnded = true
                case .fenced: fence.mark()
                case .reconcilerEnded: reconcilerEnded = true
                case .teardownRequested, .stopped: break
                }
            }
            await settleRefresh()
            reconcilerStop.notify()
            while !reconcilerEnded, let end = await group.next() {
                switch end {
                case .reconcilerEnded: reconcilerEnded = true
                case .fenced: fence.mark()
                case .teardownRequested, .syncEnded, .stopped: break
                }
            }
            let reason = fence.isFenced ? YieldReason.fenced : request.reason
            if case .run = reason.finalPass {
                await finalPass()
            }
            othersStop.notify()
            while await group.next() != nil {}
            await owner.mirror.finish()
            await environment.credentials.detach(account)
            return await close(reason: reason, lock: request.lock)
        }
    }

    /// The reconciler's last pass, bounded at 1 s (PN 1.8.3).
    private func finalPass() async {
        let reconciler = owner.reconciler
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await reconciler.finalPass() }
            group.addTask { try? await Task.sleep(for: PresentationReconciler.finalPassBound) }
            await group.next()
            group.cancelAll()
        }
    }

    /// Waits at most 5 s for an in-flight token refresh to commit (EI 1.10).
    private func settleRefresh() async {
        guard case .running(let refresher) = owner.refresher else {
            return
        }
        let clock = MeasuredClock(environment.time.continuous)
        let deadline = clock.elapsed() + Self.refreshSettleBound
        let subscription = owner.feed.subscribeToEveryCommit()
        while case .inFlight = await refresher.refreshState, clock.elapsed() < deadline {
            await withTaskGroup(of: Void.self) { group in
                group.addTask { _ = await subscription.wakeups.first { _ in true } }
                group.addTask { try? await clock.sleep(until: deadline) }
                await group.next()
                group.cancelAll()
            }
        }
    }

    /// Closes the writer: releases the lock, or keeps it for the wipe.
    private func close(reason: YieldReason, lock: LockDisposition) async -> AccountRunEnd {
        switch lock {
        case .release:
            await owner.writer.release()
            await notice(.observing(.lowerPriority))
            if reason == .fenced {
                return .fenced
            }
            await owner.crashLoop.orderlyRelease(account)
            return .released(reason)
        case .handOverForWipe:
            switch await owner.writer.releaseRetainingLock() {
            case .retained(let held):
                return .handedOver(held)
            case .alreadyReleased:
                return .fenced
            }
        }
    }

    /// Logs an ownership transition at notice (PN 1.3.2).
    private func notice(_ state: OwnershipState) async {
        Log.ownership.notice(
            "account \(self.account.rawValue, privacy: .private(mask: .hash)) \(String(describing: state), privacy: .public), generation \(self.generation.value, privacy: .public)")
    }

    /// Runs `body` until `stop` fires, then cancels it.
    private static func until(_ stop: WakeSignal, _ body: @escaping @Sendable () async -> LoopEnd) async -> LoopEnd {
        await withTaskGroup(of: LoopEnd.self) { group in
            group.addTask { await body() }
            group.addTask {
                await stop.wait(since: 0)
                return .stopped
            }
            let first = await group.next() ?? .stopped
            group.cancelAll()
            return first
        }
    }
}

/// How a lease ended.
package enum AccountRunEnd: Sendable {
    /// The owner yielded for this reason and released the lock.
    case released(YieldReason)
    /// The writer was fenced: another generation owns the store.
    case fenced
    /// The lock is held for the logout journal's wipe.
    case handedOver(RetainedOwnerLock)
}

/// Why an account's owner components could not be started.
package enum AccountStartFailure: Error, Sendable, Equatable {
    /// The composition is inconsistent (a Fabric bug).
    case composition(CompositionFailure)
    /// The store failed (writer, readers, migrations, the first transaction, the inbox).
    case store(StoreFailure)
    /// The boot session could not be read, so the identity gate cannot run (EI 1.7, backbone F20).
    case hostIdentity
}

/// How one child of the runtime's task group ended.
enum LoopEnd: Sendable, Equatable {
    /// The teardown was requested.
    case teardownRequested
    /// The sync loop returned (its stop took effect).
    case syncEnded
    /// The reconciler's loop ended.
    case reconcilerEnded
    /// A loop or helper stopped on request.
    case stopped
    /// A loop lost ownership.
    case fenced
}

/// The requested teardown, shared with the helpers that read it.
private final class TeardownBox: Sendable {
    /// The request, once made.
    let state = Mutex<TeardownRequest?>(nil)

    /// Nothing requested.
    init() {}

    /// The request, absent before one is made.
    var current: TeardownRequest? {
        state.withLock { $0 }
    }
}

/// Whether a loop saw the writer fenced, shared by the runtime's children.
private final class FenceFlag: Sendable {
    /// Whether fenced.
    private let standing = Mutex(FenceStanding.current)

    /// Not fenced yet.
    init() {}

    /// Records that a loop lost ownership.
    func mark() {
        standing.withLock { $0 = .fenced }
    }

    /// Whether a loop lost ownership.
    var isFenced: Bool {
        standing.withLock { $0 } == .fenced
    }
}

/// Whether a loop saw the writer fenced.
private enum FenceStanding: Sendable, Equatable {
    /// Not fenced.
    case current
    /// Fenced.
    case fenced
}

extension YieldReason {
    /// The precedence of reasons: `fenced` over `loggingOut` over `terminating` over `requested`.
    fileprivate var strength: Int {
        switch self {
        case .requested: 0
        case .terminating: 1
        case .loggingOut: 2
        case .fenced: 3
        }
    }
}

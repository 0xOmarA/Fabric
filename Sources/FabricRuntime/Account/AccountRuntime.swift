package import FabricAccount
package import FabricCore
package import FabricE2EE
package import FabricNotify
package import FabricSearch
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
/// bytes and cancels a request that has none; `terminating`, `loggingOut` and `fenced` cancel it), the lease's
/// attachments end (`leaseScoped`) as soon as the run sees the request, then at most 5 s for an in-flight token
/// refresh to commit (EI 1.10), for a retirement at most 5 s for the intent engine's requests already on the wire to
/// record their answers, no request starting meanwhile (EI 1.34), then the reconciler's loop stops together with the
/// background work (the intent
/// engine, the job drain and the app's bootstrap finish the step or chunk in hand and start nothing, so a catch-up's
/// backlog never delays the last pass: backbone 3.3, 9.1), then the reconciler's last pass bounded at 1 s (skipped
/// for `loggingOut` and a fenced writer, PN 1.8.5; a `loggingOut` yield waits instead, within the same bound, until
/// the center lists this process's adds, so the logout's wipe finds them: N-4), then every other loop, then the custody mirror finishes its
/// in-flight Keychain write (EI 1.7), and only then the writer closes, releasing the lock or handing it to the logout
/// journal's wipe. Nothing about the release is recorded.
///
/// ```swift
/// let runtime = try await AccountRuntime.start(context: context, environment: environment, lease: lease, identity: identity)
/// let end = await runtime.run { state in await coordinator.set(state, for: key) }   // in the coordinator's task tree
/// runtime.requestTeardown(TeardownRequest(reason: .requested, lock: .release))
/// ```
package actor AccountRuntime {
    /// How long the teardown waits for an in-flight token refresh (EI 1.10).
    package static let refreshSettleBound: Duration = .seconds(5)
    /// How long a retirement's teardown lets the intent engine's requests already on the wire record their answers
    /// (EI 1.34): a session-ending operation's 2xx can arrive just after another request had the device's end recorded.
    package static let wireSettleBound: Duration = .seconds(5)

    /// The account.
    package nonisolated let account: AccountKey
    /// The generation of this lease.
    package nonisolated let generation: OwnershipGeneration
    /// The account's context.
    let context: AccountContext
    /// The profile this lease's owner was composed for (PN 1.3.7), compared with the registry's access on every
    /// `accountsChanged`.
    package nonisolated let composedAccess: AccessProfile
    /// How the owner was composed to post (agent access 2.4); a plan that changes it yields the account with
    /// `planChanged`.
    package nonisolated let composedPosting: PostingProfile
    /// The process's environment.
    let environment: RuntimeEnvironment
    /// The composition.
    let composition: AccountComposition
    /// The owner parts.
    let owner: OwnerParts
    /// The requested teardown, once requested.
    let teardown = TeardownBox()
    /// Woken when a teardown is requested.
    let teardownRequested = WakeSignal()
    /// What other parts of the process keep over this lease, ended when the teardown begins (PN 1.15).
    let attachments = LeaseAttachments()
    /// The history sync's progress for the Settings page and the window's status; `.off` where no sync runs (the agent,
    /// a test that did not turn it on).
    package nonisolated let historySync: HistorySyncBoard
    /// Where searches ask the reading of public rooms not joined for a pass (OWNER-5).
    package nonisolated let publicReading: PublicReadingBoard

    /// Builds the owner components over a granted lease (PN 1.3.2 `acquiring → owning`).
    package static func start(
        context: AccountContext, environment: RuntimeEnvironment, lease: consuming OwnershipLease, identity: BoundIdentity,
        conditions: ProcessConditions, crashLoop: CrashLoopTracking
    ) async throws(AccountStartFailure) -> AccountRuntime {
        let composition: AccountComposition
        let searchOwner = environment.search.map { SearchFileOwner(user: context.own.user, configuration: $0) }
        do {
            composition = try AccountComposition(context: context, census: environment.resources, searchStage: searchOwner?.stage)
        } catch {
            throw .composition(error)
        }
        let generation = lease.generation
        let feed = ChangeFeed(census: environment.resources)
        let writer: FencedWriter
        do {
            writer = try FencedWriter(
                store: context.store, lease: lease, profile: context.role.connectionProfile, registry: composition.registry, sealing: context.sealing,
                feed: feed, census: environment.resources)
        } catch {
            throw .store(error)
        }
        let owner: OwnerParts
        do {
            owner = try await OwnerParts.build(
                context: context, environment: environment, composition: composition, writer: writer, feed: feed, identity: identity,
                conditions: conditions, crashLoop: crashLoop, searchOwner: searchOwner)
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
        composedAccess = context.access
        composedPosting = context.posting
        self.environment = environment
        self.composition = composition
        self.owner = owner
        self.generation = generation
        /// Whether this process runs the history sync: only the app, and only where the launch turned it on.
        let syncs: Bool =
            switch (context.role.behaviour, environment.historyFetch) {
            case (.app, .on): true
            case (.app, .off), (.agent, _): false
            }
        historySync = HistorySyncBoard(readers: owner.readers, running: syncs)
        publicReading = PublicReadingBoard(running: syncs)
    }

    /// The lease's writer (tests and the coordinator's diagnostics read through it).
    package nonisolated var writer: FencedWriter {
        owner.writer
    }

    /// The lease's readers.
    package nonisolated var readers: ReaderPool {
        owner.readers
    }

    /// The names of the projections the lease's store runs, in registration order (diagnostics and tests).
    package nonisolated var projectionNames: [ProjectionName] {
        composition.registry.names
    }

    /// The account's search file as the owner holds it (`SearchFileHandle`), for the search side's writer, move and
    /// reader; nil unless the engine switch chose the search file and it opened.
    package nonisolated var searchFile: SearchFileHandle? {
        owner.searchFile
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

    /// The account's identity server session (EI 1.37): the identity question, the server check, lookups' consent and
    /// every request to the identity server.
    package nonisolated var identity: IdentitySession {
        owner.assembly.identity
    }

    /// Whether the server restricts the account, as its requests show it, with the restricted and lifted signals
    /// (CR-W0-17); it outlives the lease.
    package nonisolated var restrictions: AccountRestrictionWatch {
        context.restrictions
    }

    /// The registered intent kinds.
    package nonisolated var kinds: IntentKindRegistry {
        owner.assembly.kinds
    }

    /// Asks the account's intent engine to try intent `id` again at once if it waits out a retry delay (the person
    /// pressed something that waits for it).
    package nonisolated func retryNow(_ id: IntentID) {
        owner.conditions.retryNow(id)
    }

    /// The receipts the account operations' answers leave, which `OwnerOperations` hands to the run that waits.
    package nonisolated var receipts: OperationReceipts {
        context.receipts
    }

    /// The lease's one decryption service (EI 1.20), over the lease's own kinds and sources: what the deferred jobs
    /// and the fetch loaders of the lease decrypt and evict through, and what the test host's `evict` line hands the
    /// compaction job, so no second service with its own ratchet cache and meter stands beside it.
    package nonisolated var decryption: DecryptionService {
        owner.assembly.services.decryption
    }

    /// The on-demand presence reads of this lease (`GET /presence/{userId}/status` merged into the lease's maps), or
    /// `notOffered` for a guest (owner decision 13).
    package nonisolated var presenceReads: PresenceReadStanding {
        owner.presenceReads
    }

    /// Asks the importer to run (another process submitted a command).
    package nonisolated func commandsSubmitted() {
        owner.importWakeups.publish(())
    }

    /// Notified as each pass of the lease's importer ends (`CommandImporter.passEnds`): the lease's own two passes (the
    /// one `ImportLoop` runs at once and the run loop's first) bring its generation to 2, and each later pass adds one
    /// (tests; CR-W13-82).
    package nonisolated var importPassEnds: WakeSignal {
        owner.importer.passEnds
    }

    /// Wakes the drain and the importer (the 5-minute safety pass, backbone 2.5).
    package nonisolated func safetyPass() {
        owner.drainWakeups.publish(())
        owner.importWakeups.publish(())
    }

    /// Hands a system event to the lease's components that must hear it before the network control does (PN 1.3.6):
    /// a wake arms the proactive refresh timer's wait for the wake's first segment. The process calls it before it
    /// sends the event to the network control and before `systemEvent(_:)`.
    package nonisolated func systemEventArriving(_ event: SystemEvent) {
        owner.systemEventArriving(event)
    }

    /// Hands a system event to the lease's components (PN 1.3.6), after `systemEventArriving(_:)`: the watchdog's path,
    /// the reconciler's wake, the custody mirror's retry and the proactive refresh timer's path and sleep moments.
    package nonisolated func systemEvent(_ event: SystemEvent) async {
        await owner.systemEvent(event)
    }

    /// The value of type `Value` that another part of the process keeps over this lease (one per type), built by
    /// `build` at the lease's first call and dropped when the lease's teardown begins, so nothing built over the
    /// lease's components outlives it (PN 1.15, MP14); `leaseEnded` from then on. The host's `paginate` line and the
    /// app's timelines keep the lease's `PaginationController` here (DC 7.4).
    package nonisolated func leaseScoped<Value: Sendable>(_ type: Value.Type, build: () -> Value) -> LeaseScoped<Value> {
        attachments.value(type, build: build)
    }

    /// Queues the user's key export (EI 1.31, the security pane's Export Keys) for `e2ee.exportKeys` and wakes the job
    /// drain; the outcome arrives on `keyExports` by the returned ticket. Requests hold a passphrase, so they live in
    /// memory only and end with the lease.
    package nonisolated func exportKeys(_ request: KeyExportRequest) -> KeyTransferTicket {
        let ticket = context.exports.submit(request)
        owner.drainWakeups.publish(())
        return ticket
    }

    /// Queues the user's key import (EI 1.31, the security pane's Import Keys) for `e2ee.importKeys` and wakes the job
    /// drain; the outcome arrives on `keyImports` by the returned ticket.
    package nonisolated func importKeys(_ request: KeyImportRequest) -> KeyTransferTicket {
        let ticket = context.imports.submit(request)
        owner.drainWakeups.publish(())
        return ticket
    }

    /// This lease's token refresher, the one writer of a new token pair (EI 1.10), which re-authenticating a
    /// soft-logged-out account hands its new pair to (ES 1.4.5); `absent` for a store that holds no credentials.
    package nonisolated var refresher: RefresherStanding {
        owner.refresher
    }

    /// The key exports of this lease, whose outcomes the security pane waits for.
    package nonisolated var keyExports: KeyTransfers<KeyExportRequest, KeyExportOutcome> {
        context.exports
    }

    /// The key imports of this lease, whose outcomes the security pane waits for.
    package nonisolated var keyImports: KeyTransfers<KeyImportRequest, KeyImportOutcome> {
        context.imports
    }

    /// The UI role was activated: the reconciler passes at once (PN 1.8.3), and a sync waiting a pause after connection
    /// failures requests again at once, its streak started again at most once per minute (`SyncStopSwitch.retrySoon()`):
    /// the person brought Fabric forward and should not wait out a minute's pause to see whether the server is back.
    package nonisolated func activated() {
        owner.reconciler.wake(.activation)
        owner.stop.retrySoon()
    }

    /// Whether the lease's reconciler has nothing to do until a new trigger (`PresentationReconciler.settlement()`):
    /// the host's `reconciler` line answers it (PN 4.4), so a test knows every pass an earlier trigger caused has ended.
    package nonisolated func reconcilerSettlement() async -> ReconcilerSettlement {
        await owner.reconciler.settlement()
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
    /// returns how the lease ended. `announce` hears the lease's `yielding` state as soon as the run sees the request
    /// (PN 1.3.2), and once more with `fenced` when the writer turns out fenced during the teardown, so the
    /// coordinator publishes it between `owning` and the state that follows the release.
    package func run(announcing announce: @escaping @Sendable (OwnershipState) async -> Void) async -> AccountRunEnd {
        let owner = owner
        let reconcilerStop = WakeSignal()
        let workStop = WakeSignal()
        let othersStop = WakeSignal()
        let teardownSignal = teardownRequested
        let jitter = environment.syncJitter
        let supervisor = LoopSupervisor(account: account, board: environment.board, time: environment.time, jitter: SupervisorJitter { jitter.next() })
        let fence = FenceFlag()
        let activity = environment.time.activity
        let preparation = await prepareRequests(until: teardownSignal)
        return await withTrackedTaskGroup(in: activity, of: LoopEnd.self) { group in
            group.addTask("owner.teardownRequest") {
                await teardownSignal.wait(since: 0)
                return .teardownRequested
            }
            var syncEnded = false
            var reconcilerEnded = false
            if case .teardownRequested = preparation {
                syncEnded = true
                reconcilerEnded = true
            } else {
            // The helpers first: building them takes every subscription they follow, so the commit of the first sync,
            // which asks the server not to wait, reaches each of them whatever order the tasks run in. The sync loop
            // takes the proof that they were built.
            let teardown = teardown
            let helpers = owner.helpers(teardown: { [self] request in requestTeardown(request) }, requested: { teardown.current })
            let built = helpers.built
            for helper in helpers.tasks {
                group.addTask("owner.helper") {
                    await Self.until(othersStop, in: activity) {
                        await helper()
                        return .stopped
                    }
                }
            }
            group.addTask("owner.sync") {
                do {
                    try await supervisor.supervise(restarts: owner.watchdog, stop: owner.stop) { liveness in owner.syncLoop(liveness, after: built) }
                } catch {
                    fence.mark()
                }
                return .syncEnded
            }
            group.addTask("owner.reconciler") {
                let end = await Self.until(reconcilerStop, in: activity) {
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
            for loop in owner.workLoops(supervisor: supervisor) {
                group.addTask("owner.work") { await Self.until(workStop, in: activity, loop) }
            }
            for loop in owner.otherLoops(supervisor: supervisor) {
                group.addTask("owner.loop") { await Self.until(othersStop, in: activity, loop) }
            }
            if case .app = context.role.behaviour, case .on = environment.historyFetch {
                let reading = publicHistoryLoop()
                group.addTask("owner.publicHistory") {
                    await Self.until(othersStop, in: activity) {
                        do {
                            try await supervisor.supervise { _ in reading }
                            return .stopped
                        } catch {
                            return .fenced
                        }
                    }
                }
            }
            if case .app = context.role.behaviour, case .on = environment.historyFetch {
                let fetch = historyFetchLoop()
                group.addTask("owner.historyFetch") {
                    await Self.until(othersStop, in: activity) {
                        do {
                            try await supervisor.supervise { _ in fetch }
                            return .stopped
                        } catch {
                            return .fenced
                        }
                    }
                }
            }
            }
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
            attachments.end()
            environment.ephemeral.relay(for: account).endLease(owner.ephemeral)
            await notice(.yielding(request.reason))
            await announce(.yielding(request.reason))
            switch request.reason {
            case .requested, .retired, .accessChanged, .planChanged: _ = await environment.network.control.cancelByteLessSync(of: account)
            case .terminating, .fenced, .loggingOut: break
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
            if case .retired = request.reason {
                await settleRequestsOnTheWire()
            }
            reconcilerStop.notify()
            workStop.notify()
            while !reconcilerEnded, let end = await group.next() {
                switch end {
                case .reconcilerEnded: reconcilerEnded = true
                case .fenced: fence.mark()
                case .teardownRequested, .syncEnded, .stopped: break
                }
            }
            let reason = fence.isFenced ? YieldReason.fenced : request.reason
            if reason != request.reason {
                await notice(.yielding(reason))
                await announce(.yielding(reason))
            }
            switch reason.finalPass {
            case .run:
                await finalPass()
            case .skip:
                if case .loggingOut = reason {
                    await owner.reconciler.awaitListingBeforeWipe()
                }
            }
            othersStop.notify()
            while await group.next() != nil {}
            await owner.mirror.finish()
            await environment.credentials.detach(account)
            return await close(reason: reason, lock: request.lock)
        }
    }
}

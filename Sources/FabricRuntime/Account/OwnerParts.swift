internal import FabricAPI
internal import FabricAccount
internal import FabricCore
internal import FabricE2EE
internal import FabricNotify
internal import FabricStore
internal import FabricSync
internal import FabricWork
internal import os

/// The owner components of one lease (PN 1.3.5; backbone 3.4): built from the writer after acquisition, destroyed
/// before it closes, none outliving its generation.
struct OwnerParts: Sendable {
    /// The account's context.
    let context: AccountContext
    /// The process's environment.
    let environment: RuntimeEnvironment
    /// The fenced writer.
    let writer: FencedWriter
    /// The readers.
    let readers: ReaderPool
    /// The writer's change feed.
    let feed: ChangeFeed
    /// Kinds, handlers, jobs and crypto services.
    let assembly: OwnerAssembly
    /// The custody mirror.
    let mirror: CustodyMirror
    /// The outbound custody.
    let custody: GateCustody
    /// The sync engine's stop, shared by every run.
    let stop: SyncStopSwitch
    /// How the sync engine stopped.
    let stops: SyncStops
    /// The sync loop's watchdog.
    let watchdog: DeliveryWatchdog
    /// The poster.
    let reconciler: PresentationReconciler
    /// The ledger's deadline timer.
    let ledgerDeadlines: LedgerDeadlines
    /// The verification flows' deadline timer.
    let verificationDeadlines: VerificationDeadlines
    /// The owner-only token refresher, when the store holds credentials.
    let refresher: RefresherStanding
    /// The account's inbox submitter.
    let submitter: InboxCommandSubmitter
    /// The importer.
    let importer: CommandImporter
    /// This process's submissions, forwarded to the importer.
    let importTrigger: ImportTrigger
    /// The importer's wakeups.
    let importWakeups: RuntimeBroadcast<Void>
    /// The drain's wakeups.
    let drainWakeups: RuntimeBroadcast<Void>
    /// The proactive refresh timer's moments.
    let refreshMoments: RuntimeBroadcast<RefreshMoment>
    /// The intent engine's conditions.
    let conditions: AccountWorkConditions
    /// The process's path and wakes.
    let processConditions: ProcessConditions
    /// The agent's crash-loop count, when this process keeps one.
    let crashLoop: CrashLoopTracking

    /// Builds every owner component over `writer` (PN 1.3.2 `acquiring → owning`).
    static func build(
        context: AccountContext, environment: RuntimeEnvironment, composition: AccountComposition, writer: FencedWriter, feed: ChangeFeed,
        identity: BoundIdentity, conditions: ProcessConditions, crashLoop: CrashLoopTracking
    ) async throws(AccountStartFailure) -> OwnerParts {
        let role = context.role.processRole
        let readers: ReaderPool
        do {
            _ = try await writer.runPendingMigrations(composition.modules, trace: TraceID.random(), context: Self.plainContext())
            readers = try ReaderPool(store: context.store, connections: .forRole(role), profile: ConnectionProfile(role), sealing: context.sealing)
        } catch {
            throw .store(error)
        }
        let mirror = CustodyMirror(
            lease: writer, identity: identity, watermarks: StoreWatermarkSource(readers: readers), maintainer: environment.custodian.maintainer)
        let custody = GateCustody(gate: IdentityGateObserver(readers: readers, feed: feed), mirror: mirror, initial: await mirror.state)
        let assembly: OwnerAssembly
        do {
            assembly = try OwnerAssembly(
                context: context,
                lease: LeaseParts(
                    writer: writer, readers: readers, feed: feed, projections: composition.projections, registryOfProjections: composition.registry,
                    custody: custody, registry: environment.registry, inputIdle: environment.attention.idleSource, time: environment.time))
        } catch {
            throw .composition(error)
        }
        try await firstTransaction(context: context, environment: environment, writer: writer, assembly: assembly)
        try await crashLoop.ownershipStarted(context.key, readers: readers)
        let reconciler = PresentationReconciler(
            parts: ReconcilerParts(
                account: context.key, presenter: environment.presenter, authorization: environment.authorization, ledger: composition.ledger,
                writer: writer, readers: readers, feed: feed, renderer: environment.renderer, build: environment.build, list: environment.deliveredList,
                health: environment.board),
            time: environment.time)
        let inbox: InboxWriter
        do {
            try await reconciler.prepare()
            inbox = try await InboxWriter.open(context.store.paths, profile: ConnectionProfile(role), sealing: context.sealing, modules: try Self.inboxModules())
        } catch {
            throw .store(error)
        }
        let refresher: RefresherStanding
        do {
            refresher = .running(
                try await TokenRefresher.start(
                    writer: writer, account: context.key, registry: environment.registry, sender: context.sender, estimate: context.estimate,
                    time: environment.time))
        } catch {
            Log.identity.notice("no token refresher for this lease: \(String(describing: error), privacy: .public)")
            refresher = .absent
        }
        switch refresher {
        case .running(let running): await environment.credentials.attach(context.key, readers: readers, route: .owner(running))
        case .absent: await environment.credentials.attach(context.key, readers: readers, route: .nonOwner(PassiveRefreshRequests()))
        }
        let trigger = ImportTrigger()
        await environment.network.control.ownershipAcquired()
        return OwnerParts(
            context: context, environment: environment, writer: writer, readers: readers, feed: feed, assembly: assembly, mirror: mirror,
            custody: custody, stop: SyncStopSwitch(), stops: SyncStops(),
            watchdog: DeliveryWatchdog(account: context.key, board: environment.board, awake: environment.time.suspending),
            reconciler: reconciler,
            ledgerDeadlines: LedgerDeadlines(
                ledger: composition.ledger, writer: writer, readers: readers, feed: feed, homeserver: LedgerHomeserverClock(clock: context.homeserverClock),
                time: environment.time),
            verificationDeadlines: VerificationDeadlines(
                service: assembly.services.verification, writer: writer, readers: readers, feed: feed, continuous: environment.time.continuous),
            refresher: refresher,
            submitter: InboxCommandSubmitter(inbox: inbox, account: context.key, role: role, signals: environment.signals, localImports: trigger),
            importer: CommandImporter(inbox: inbox, writer: writer, handlers: assembly.handlers, context: environment.attention.workContexts),
            importTrigger: trigger, importWakeups: RuntimeBroadcast(buffer: 1), drainWakeups: RuntimeBroadcast(buffer: 1),
            refreshMoments: RuntimeBroadcast(), conditions: AccountWorkConditions(process: conditions, generation: CredentialEpoch(0)),
            processConditions: conditions, crashLoop: crashLoop)
    }

    /// The owner's first fenced transaction after the schema steps (PN 1.3.2, EI 1.7, 1.12): the identity gate's
    /// acquisition step with the boot session converted for the store, then the device bootstrap checklist.
    private static func firstTransaction(
        context: AccountContext, environment: RuntimeEnvironment, writer: FencedWriter, assembly: OwnerAssembly
    ) async throws(AccountStartFailure) {
        let boot: BootSessionID
        do {
            boot = try BootSessionID(bytes: try environment.host.bootSession().bytes)
        } catch {
            throw .hostIdentity
        }
        let gate = assembly.services.gate
        let drivers = BootstrapDrivers([IdentityGateDriver(gate: gate), DeviceKeysDriver(keys: assembly.services.keys)])
        do {
            _ = try await writer.write(.job(Self.acquisitionJob, TraceID.random()), context: plainContext()) { txn throws(StoreFailure) in
                _ = try gate.onAcquire(bootSession: boot, in: &txn)
                _ = try DeviceBootstrap.evaluate(with: drivers, in: &txn)
            }
        } catch {
            throw .store(error)
        }
    }

    /// The origin of the acquisition's first transaction.
    static let acquisitionJob = JobName("runtime.acquire")

    /// A context without attention facts, for the runtime's own transactions.
    static func plainContext() -> CommitContext {
        let now = ContinuousClock.now
        return CommitContext(attention: .none, now: now, receivedAt: now)
    }

    /// The inbox's modules.
    private static func inboxModules() throws(StoreFailure) -> SchemaModuleSet {
        do {
            return try SchemaModuleSet.inbox
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "inbox module set: \(error)"))
        }
    }

    /// The sync loop of one supervised run.
    func syncLoop(_ liveness: LivenessReporter) -> SyncLoop {
        SyncLoop(parts: { liveness in syncParts(liveness) }, stop: stop, stops: stops)
    }

    /// The sync engine's parts of one run: the watched sender and observer, the role's filter and presence, the
    /// attention-carrying commit contexts.
    func syncParts(_ liveness: LivenessReporter) -> SyncEngineParts {
        let paths = environment.paths
        let teardownCheck: @Sendable () -> Void =
            switch context.role.behaviour {
            case .app: {}
            case .agent: { [stop] in
                if case .running = RoleLock.isAppRunning(paths) {
                    stop.request(.requested)
                }
            }
            }
        return SyncEngineParts(
            store: context.store, writer: writer, readers: readers,
            sender: WatchedSender(base: context.sender, watchdog: watchdog, beforeRequest: teardownCheck), bytes: context.bytes,
            crypto: assembly.services.ingest, kinds: assembly.kinds, user: context.user, role: context.role.syncRole, time: environment.time,
            observer: SyncWatch(watchdog: watchdog, liveness: liveness), contexts: environment.attention.syncContexts)
    }

    /// The owner's other supervised loops, each returning when stopped or fenced.
    func otherLoops(supervisor: LoopSupervisor) -> [@Sendable () async -> LoopEnd] {
        let writer = writer
        let readers = readers
        let feed = feed
        let kinds = assembly.kinds
        let jobs = assembly.jobs
        let conditions = conditions
        let time = environment.time
        let contexts = environment.attention.workContexts
        let role = context.role.drainRole
        let importer = importer
        let importWakeups = importWakeups
        let drainWakeups = drainWakeups
        let ledgerDeadlines = ledgerDeadlines
        let verificationDeadlines = verificationDeadlines
        var loops: [@Sendable () async -> LoopEnd] = [
            Self.supervised(supervisor) {
                IntentLoop { IntentEngine(writer: writer, readers: readers, feed: feed, kinds: kinds, conditions: conditions, time: time, context: contexts) }
            },
            Self.supervised(supervisor) { ImportLoop(importer: importer, wakeups: importWakeups, clock: time.continuous) },
            Self.supervised(supervisor) {
                DrainLoop(drain: { JobDrain(writer: writer, readers: readers, jobs: jobs, role: role, time: time, context: contexts) }, wakeups: drainWakeups)
            },
            Self.supervised(supervisor) { LedgerDeadlinesLoop(deadlines: ledgerDeadlines) },
            Self.supervised(supervisor) { VerificationDeadlinesLoop(deadlines: verificationDeadlines) },
        ]
        if case .app = context.role.behaviour {
            let parts: @Sendable (LivenessReporter) -> SyncEngineParts = { liveness in syncParts(liveness) }
            let stop = stop
            loops.append(Self.supervised(supervisor) { BootstrapLoop(parts: parts, stop: stop, feed: feed) })
        }
        return loops
    }

    /// The owner's helpers: the watchdog, the custody mirror (a lag inherited from the previous lease is written at once,
    /// then after every commit) and its state, the conditions, the credential store's
    /// follow-ups, the refresh timer, the wakeup forwarders, the cross-process commit signal, and in the agent the
    /// `app.lock` check at every commit.
    func helpers(
        teardown: @escaping @Sendable (TeardownRequest) -> Void, requested: @escaping @Sendable () -> TeardownRequest?
    ) -> [@Sendable () async -> Void] {
        let owner = self
        let account = context.key
        let credentials = environment.credentials
        let custodian = environment.custodian
        var helpers: [@Sendable () async -> Void] = [
            { await owner.watchdog.watch() },
            { await owner.mirror.follow(owner.feed) },
            { await owner.mirror.commitObserved() },
            { await owner.custody.followMirror() },
            { await owner.conditions.follow(process: owner.processConditions) },
            { await owner.conditions.follow(credentials.generationChanges(account)) },
            { await credentials.follow(account, feed: owner.feed) },
            { await credentials.follow(account, sealingKey: custodian.sealingKey(for: account)) },
            {
                for await _ in owner.importTrigger.wakeups {
                    owner.importWakeups.publish(())
                }
            },
            { await owner.followCommits(teardown: teardown) },
            { await CommitSignalPoster(feed: owner.feed, signals: owner.environment.signals, account: account, clock: owner.environment.time.continuous).run() },
        ]
        if case .agent(let store, _) = crashLoop {
            helpers.append { await owner.publishYieldLiveness(store: store, requested: requested) }
        }
        if case .running(let refresher) = refresher {
            helpers.append { await ProactiveRefreshTimer(refresher: refresher, time: owner.environment.time).run(owner.refreshMoments.subscribe()) }
        }
        return helpers
    }

    /// Follows commits for the lease: every commit wakes the drain; the first committed final segment is a refresh
    /// moment and clears the agent's crash-loop count; in the agent a UI role holding `app.lock` at a commit boundary
    /// is handled like `yieldRequested` (backbone 3.3: a lost signal costs at most the response in flight).
    private func followCommits(teardown: @escaping @Sendable (TeardownRequest) -> Void) async {
        let subscription = feed.subscribeToEveryCommit()
        var firstSegment = FirstSegment.awaiting
        for await _ in subscription.wakeups {
            let records = subscription.drain()
            drainWakeups.publish(())
            if case .awaiting = firstSegment, records.contains(where: Self.isFinalSegment) {
                firstSegment = .committed
                refreshMoments.publish(.firstSegmentCommitted)
                await crashLoop.finalSegmentCommitted(context.key)
            }
            if case .agent = context.role.behaviour, case .running = RoleLock.isAppRunning(environment.paths) {
                teardown(TeardownRequest(reason: .requested, lock: .release))
            }
        }
    }

    /// While the agent yields on request and finishes a response, bumps `agent_account.yield_liveness` at most once
    /// per second for every byte or committed segment, which the app's escalation reads as liveness (PN 1.3.3).
    private func publishYieldLiveness(store: AgentStatusStore, requested: @escaping @Sendable () -> TeardownRequest?) async {
        let clock = MeasuredClock(environment.time.continuous)
        var lastBump = Duration.zero - .seconds(1)
        while !Task.isCancelled {
            let generation = watchdog.reportGeneration
            await watchdog.waitForReport(since: generation)
            guard let request = requested(), request.reason == .requested else {
                continue
            }
            let now = clock.elapsed()
            guard now - lastBump >= .seconds(1) else {
                continue
            }
            lastBump = now
            do {
                try await store.bumpYieldLiveness(context.key)
            } catch {
                Log.ownership.error("yield liveness could not be published: \(String(describing: error), privacy: .public)")
            }
        }
    }

    /// Hands a system event to the lease's components (PN 1.3.6); a wake or an unlock retries an unavailable custody
    /// mirror (EI 1.7: there is no timer loop).
    func systemEvent(_ event: SystemEvent) async {
        switch event {
        case .didWake: await mirror.retry(after: .wake)
        case .sessionActive: await mirror.retry(after: .sessionUnlocked)
        case .path, .willSleep, .sessionInactive, .displaysAsleep, .displaysAwake: break
        }
        switch event {
        case .path(.satisfied):
            watchdog.pathChanged(.satisfied)
            refreshMoments.publish(.pathChanged)
        case .path(.unsatisfied):
            watchdog.pathChanged(.unsatisfied)
            refreshMoments.publish(.pathChanged)
        case .didWake:
            reconciler.wake(.wake)
            refreshMoments.publish(.didWake)
        case .willSleep:
            refreshMoments.publish(.willSleep)
        case .sessionActive, .sessionInactive, .displaysAsleep, .displaysAwake:
            break
        }
    }

    /// A supervised loop as a child: returns `stopped` when cancelled, `fenced` when ownership was lost.
    private static func supervised<Loop: SupervisedLoop>(_ supervisor: LoopSupervisor, _ make: @escaping @Sendable () -> Loop) -> @Sendable () async -> LoopEnd {
        {
            do {
                try await supervisor.supervise { _ in make() }
                return .stopped
            } catch {
                return .fenced
            }
        }
    }

    /// Whether a commit applied a sync response's final segment.
    private static func isFinalSegment(_ record: CommitRecord) -> Bool {
        if case .syncBatch(_, _, .final, _) = record.origin {
            return true
        }
        return false
    }
}

/// Whether the lease's first final segment committed.
private enum FirstSegment: Sendable {
    /// Not yet.
    case awaiting
    /// Committed.
    case committed
}

/// The owner's token refresher, or why there is none.
enum RefresherStanding: Sendable {
    /// Running.
    case running(TokenRefresher)
    /// The store holds no credentials (a test store, or creation unfinished): requests use whatever the credential
    /// source answers and nothing is refreshed by this owner.
    case absent
}

/// Refresh requests of a process that does not own the account: the owner refreshes at its own next rejection, so
/// asking it sooner is only a latency gain no signal carries yet; nothing is sent.
struct PassiveRefreshRequests: RefreshRequesting {
    /// Asks nothing.
    func requestRefresh(for account: AccountKey) async {}
}

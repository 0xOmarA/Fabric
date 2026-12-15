internal import FabricAPI
package import FabricAccount
internal import FabricCore
internal import FabricE2EE
internal import FabricNet
internal import FabricNotify
internal import FabricStore
internal import FabricSearch
internal import FabricSync
internal import FabricWork
internal import Foundation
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
    /// The stream's freshness as the lease learns it, reported to the environment's `FreshnessReporting` (the app's
    /// freshness board; CR-W13-164).
    let freshness: AccountFreshness
    /// The poster.
    let reconciler: PresentationReconciler
    /// The ledger's deadline timer.
    let ledgerDeadlines: LedgerDeadlines
    /// The verification flows' deadline timer.
    let verificationDeadlines: VerificationDeadlines
    /// The owner-only token refresher, when the store holds credentials.
    let refresher: RefresherStanding
    /// The cleanup pass of the account's staged media (DC 12.5).
    let stagedSweep: StagedMediaSweep
    /// The account's inbox submitter.
    let submitter: InboxCommandSubmitter
    /// The importer.
    let importer: CommandImporter
    /// This process's submissions, forwarded to the importer.
    let importTrigger: ImportTrigger
    /// The importer's wakeups.
    let importWakeups: TrackedFanOut<Void>
    /// The drain's wakeups.
    let drainWakeups: TrackedFanOut<Void>
    /// The gate of the intent engine's requests on the wire, one for every engine of the lease: a retirement's teardown
    /// closes it and lets the requests already out record their answers (EI 1.34).
    let wire = WireGate()
    /// The recoveries that end the drain's backoffs (the path returned or changed, the Mac woke), each followed by a
    /// wakeup (`followRecoveries(_:)`).
    let drainRecoveries: RecoveryRequests
    /// The proactive refresh timer's moments.
    let refreshMoments: TrackedFanOut<RefreshMoment>
    /// The watch that announces the first sync segment of the lease and of every wake into `refreshMoments`; its first
    /// wait starts when the lease is built, before any sync request.
    let firstSegments: FirstSegmentWatch
    /// The intent engine's conditions.
    let conditions: AccountWorkConditions
    /// The process's path and wakes.
    let processConditions: ProcessConditions
    /// The agent's crash-loop count, when this process keeps one.
    let crashLoop: CrashLoopTracking
    /// The lease's typing and presence: one value for the whole lease, handed to every supervised sync run so a
    /// watchdog restart keeps the maps, and attached to the account's relay (`AccountEphemeral`) until the lease ends.
    let ephemeral: EphemeralState
    /// The on-demand presence reads over `ephemeral`, for a member only: guests do not use presence (owner decision 13).
    let presenceReads: PresenceReadStanding
    /// The account's search file as acquisition opened it, for the search side (`SearchFileHandle`): the writer's
    /// connections (`FencedWriter.searchConnection`), two store readers with it attached as `search` (one snapshot
    /// reads the file and vouches from the store), and its replacement. Nil when the switch did not choose the search
    /// file, or it or its readers could not be opened.
    let searchFile: SearchFileHandle?
    /// The owner's side of the search file (`SearchFileOwner`, from the process's engines), whose stage the composition
    /// registered; nil unless the switch chose the search file. It runs with the owner's loops once the file opened.
    let searchOwner: (any SearchFileOwner)?

    /// The language codes of the user's preferred languages, most preferred first, without repeats (`fr-CA` and `fr`
    /// are both `fr`).
    private static func preferredLanguages() -> [String] {
        Locale.preferredLanguages.reduce(into: [String]()) { codes, identifier in
            if let code = Locale(identifier: identifier).language.languageCode?.identifier, !codes.contains(code) {
                codes.append(code)
            }
        }
    }

    /// Builds every owner component over `writer` (PN 1.3.2 `acquiring → owning`). The agent's crash-loop start is
    /// recorded only once every step that can fail has passed and before the first request (PN 1.10.2): a start that
    /// fails here did not die, the coordinator tries it again on the backoff, and counting it would raise
    /// `catchUpKeepsFailing` after three such retries (CR-W13-163).
    static func build(
        context: AccountContext, environment: RuntimeEnvironment, composition: AccountComposition, writer: FencedWriter, feed: ChangeFeed,
        identity: BoundIdentity, conditions: ProcessConditions, crashLoop: CrashLoopTracking, searchOwner: (any SearchFileOwner)? = nil
    ) async throws(AccountStartFailure) -> OwnerParts {
        let role = context.role
        let readers: ReaderPool
        do {
            _ = try await writer.runPendingMigrations(composition.modules, trace: TraceID.random(), context: Self.plainContext(environment.time))
            readers = try ReaderPool(
                store: context.store, connections: role.readerCount, profile: role.connectionProfile, sealing: context.sealing,
                census: environment.resources)
        } catch {
            throw .store(error)
        }
        let searchFile: SearchFileHandle? =
            if searchOwner != nil {
                await Self.searchFile(context: context, environment: environment, writer: writer)
            } else {
                nil
            }
        let retired = await Self.retiredStores(of: context, environment: environment)
        let mirror = CustodyMirror(
            lease: writer, identity: identity, watermarks: StoreWatermarkSource(readers: readers), maintainer: environment.custodian.maintainer)
        let custody = GateCustody(
            gate: IdentityGateObserver(readers: readers, feed: feed, time: environment.time), mirror: mirror, initial: await mirror.state)
        let assembly: OwnerAssembly
        do {
            assembly = try OwnerAssembly(
                context: context,
                lease: LeaseParts(
                    writer: writer, readers: readers, feed: feed, projections: composition.projections, registryOfProjections: composition.registry,
                    custody: custody, registry: environment.registry, inputIdle: environment.attention.idleSource, time: environment.time,
                    salvage: RuntimeSalvageSources(retired: retired, environment: environment),
                    held: RuntimeHeldSources(retired: retired, environment: environment),
                    commitContext: { [attention = environment.attention, time = environment.time] in attention.context(receivedAt: time.continuousNow) },
                    languages: Self.preferredLanguages(), census: environment.resources, onlineTime: { [conditions] in conditions.onlineTime }))
        } catch {
            throw .composition(error)
        }
        try await firstTransaction(
            context: context, environment: environment, writer: writer, assembly: assembly, retired: retired,
            searchSalt: searchFile?.file.identity.salt)
        let reconciler = PresentationReconciler(
            parts: ReconcilerParts(
                account: context.key, presenter: environment.presenter, authorization: environment.authorization, ledger: composition.ledger,
                writer: writer, readers: readers, feed: feed, renderer: environment.renderer, build: environment.build, list: environment.deliveredList,
                poster: role.posterRole, health: environment.board, activity: environment.activity,
                accountForMessageSubtitle: { [registry = environment.registry, key = context.key, user = context.account.userId] in
                    guard let rows = try? await registry.accounts(), rows.contains(where: { $0.key != key && $0.isSignedIn }) else { return nil }
                    return user
                }),
            time: environment.time, census: environment.resources)
        let inbox: InboxWriter
        do {
            try await reconciler.prepare()
            inbox = try await InboxWriter.open(context.store.paths, profile: role.connectionProfile, sealing: context.sealing, modules: try Self.inboxModules())
        } catch {
            throw .store(error)
        }
        try await crashLoop.ownershipStarted(context.key, readers: readers)
        let refresher: RefresherStanding
        do {
            refresher = .running(
                try await TokenRefresher.start(
                    writer: writer, account: context.key, registry: environment.registry, sender: context.sender, estimate: context.estimate,
                    time: environment.time))
        } catch {
            Log.identity.notice("no token refresher for this lease: \(cases: error)")
            refresher = .absent
        }
        switch refresher {
        case .running(let running): await environment.credentials.attach(context.key, readers: readers, route: .owner(running))
        case .absent: await environment.credentials.attach(context.key, readers: readers, route: .nonOwner(PassiveRefreshRequests()))
        }
        // Before any loop runs: a program command an older build imported, which this build would not import without
        // the approval its grant now asks for, is cancelled while it has not left this Mac (agent access 4.2, 4.7).
        let agentGate = AgentAskImportGate(paths: environment.paths, profile: role.connectionProfile, sealing: context.sealing)
        await AgentIntentSweep.run(
            writer: writer, readers: readers, kinds: assembly.kinds, gate: agentGate, account: context.key, context: environment.attention.workContexts,
            time: environment.time)
        let trigger = ImportTrigger()
        let moments = TrackedFanOut<RefreshMoment>(buffering: .bufferingNewest(64))
        await environment.network.control.ownershipAcquired()
        let ephemeral = environment.ephemeral.relay(for: context.key).beginLease()
        let presenceReads: PresenceReadStanding =
            switch context.access {
            case .member: .composed(PresenceReads(sender: context.sender, account: context.key, ephemeral: ephemeral, time: environment.time))
            case .guest: .notOffered
            }
        return OwnerParts(
            context: context, environment: environment, writer: writer, readers: readers, feed: feed, assembly: assembly, mirror: mirror,
            custody: custody, stop: SyncStopSwitch(), stops: SyncStops(),
            watchdog: DeliveryWatchdog(account: context.key, board: environment.board, time: environment.time),
            freshness: AccountFreshness(account: context.key, reporting: environment.freshness, path: PathAvailability(conditions.path)),
            reconciler: reconciler,
            ledgerDeadlines: LedgerDeadlines(
                ledger: composition.ledger, writer: writer, readers: readers, feed: feed, homeserver: LedgerHomeserverClock(clock: context.homeserverClock),
                time: environment.time, census: environment.resources),
            verificationDeadlines: VerificationDeadlines(
                service: assembly.services.verification, writer: writer, readers: readers, feed: feed, time: environment.time),
            refresher: refresher,
            stagedSweep: StagedMediaSweep(readers: readers, staging: context.store.paths.staging, inbox: inbox),
            submitter: InboxCommandSubmitter(
                inbox: inbox, account: context.key, role: role.processRole, signals: environment.signals, localImports: trigger,
                stamping: environment.commandStamping),
            importer: CommandImporter(
                inbox: inbox, writer: writer, handlers: assembly.handlers, time: environment.time,
                context: environment.attention.workContexts, wallClock: environment.boundClock,
                agentGate: agentGate, account: context.key, build: environment.build.bytes),
            importTrigger: trigger, importWakeups: TrackedFanOut(buffering: .bufferingNewest(1)),
            drainWakeups: TrackedFanOut(buffering: .bufferingNewest(1)), drainRecoveries: RecoveryRequests(), refreshMoments: moments,
            firstSegments: FirstSegmentWatch(feed: feed, moments: moments),
            conditions: AccountWorkConditions(process: conditions, generation: CredentialEpoch(0)),
            processConditions: conditions, crashLoop: crashLoop, ephemeral: ephemeral, presenceReads: presenceReads, searchFile: searchFile,
            searchOwner: searchOwner)
    }

    /// The user's retired accounts on this Mac, read from the registry before the first transaction (EI 1.11, 1.12): the
    /// devices `retiredSessionsOffered` offers and the sources of `e2ee.salvageRetired`. A registry that cannot be read
    /// now gives none; the next acquisition reads it again.
    private static func retiredStores(of context: AccountContext, environment: RuntimeEnvironment) async -> RetiredStores {
        do throws(RegistryFailure) {
            return try await RetiredStores.of(
                user: context.account.userId, on: context.account.homeserver, in: environment.registry, paths: environment.paths)
        } catch {
            Log.ownership.error("the retired accounts of the user could not be read: \(cases: error)")
            return RetiredStores(accounts: [])
        }
    }

    /// The owner's first fenced transaction after the schema steps (PN 1.3.2, EI 1.7, 1.12, 1.27): the identity gate's
    /// acquisition step with the boot session converted for the store, then the device bootstrap checklist with the drivers
    /// of the identity gate, the device keys, cross-signing, the old-sessions offer (its devices read from the registry
    /// before the transaction), the held verifications (`CrossSigningReadinessLoop` evaluates the cross-signing item
    /// again once the own keys are known, and re-checks the held verifications after every trust commit) and the backup
    /// decision (`BackupDecisionLoop` evaluates it again once the version read, `m.key_backup` or a held key moves it), and for a member
    /// the backup version read every acquisition asks for (`e2ee.readBackupVersion`, one live read however many owners
    /// asked), so uploads and restores start from the server's current version rather than the one an earlier lease last
    /// read. A guest owner (PN 1.3.7) confirms its gate from local evidence and composes the gate and device-key drivers
    /// only, so it evaluates `identityGateConfirmed` and `deviceKeysPublished` and starts nothing else (no backup read: a
    /// guest has no backup, EI 1.36). A member owner whose store still holds an upgrade journal (an upgraded guest's first
    /// member lease, EI 1.36 step 6) publishes what the guest held (DC 9.10) and deletes the journal in the same
    /// transaction. The history bundles a store before `e2ee` version 15 left clear are sealed here, so their keys never
    /// outlive the first ownership after the upgrade (EI 1.30).
    private static func firstTransaction(
        context: AccountContext, environment: RuntimeEnvironment, writer: FencedWriter, assembly: OwnerAssembly, retired: RetiredStores,
        searchSalt: SearchFileSalt?
    ) async throws(AccountStartFailure) {
        let boot: BootSessionID
        do {
            boot = try BootSessionID(bytes: try environment.host.bootSession().bytes)
        } catch {
            throw .hostIdentity
        }
        let gate = assembly.services.gate
        let evidence = context.access.gateEvidence
        let drivers: BootstrapDrivers
        switch context.access {
        case .member:
            drivers = BootstrapDrivers([
                IdentityGateDriver(gate: gate), DeviceKeysDriver(keys: assembly.services.keys),
                CrossSigningDriver(own: context.own, operations: IdentityOperations(kinds: assembly.kinds), material: .generate()),
                RetiredSessionsDriver(offering: retired.devices(except: context.own.device)),
                HeldVerificationsDriver(own: context.own, creator: IntentCreator(kinds: assembly.kinds)),
                BackupDecidedDriver(own: context.own),
            ])
        case .guest:
            drivers = BootstrapDrivers([IdentityGateDriver(gate: gate), DeviceKeysDriver(keys: assembly.services.keys)])
        }
        let profile = context.access
        let held = HeldStatePublication(kinds: assembly.kinds)
        let backupReads = BackupVersionReads(creator: IntentCreator(kinds: assembly.kinds))
        do {
            _ = try await writer.write(.job(Self.acquisitionJob, TraceID.random()), context: plainContext(environment.time)) { txn throws(StoreFailure) in
                _ = try gate.onAcquire(bootSession: boot, evidence: evidence, in: &txn)
                try PendingBundleStore.sealClearFiles(in: &txn)
                if let searchSalt {
                    try SearchMoveMirror.finishIfEmpty(searchSalt, in: &txn)
                }
                if case .member = profile, case .found = try GuestUpgradeRecord.read(in: txn) {
                    try held.publish(in: &txn)
                    try GuestUpgradeRecord.delete(in: &txn)
                }
                _ = try DeviceBootstrap.evaluate(with: drivers, in: &txn)
                if case .member = profile {
                    try SecretRequests.retireBackupRequest(in: &txn)
                    try backupReads.request(in: &txn)
                }
            }
        } catch {
            throw .store(error)
        }
    }

    /// The origin of the acquisition's first transaction.
    static let acquisitionJob = JobName("runtime.acquire")

    /// The account's search file for the search side: opened as `openSearchFile` opens it, with two store readers that
    /// attach it read-only; a replacement (`SearchFileHandle.replace`) opens the new file's readers the same way. Nil
    /// when the file or its readers could not be opened. Acquisition calls this only with a search file owner.
    private static func searchFile(context: AccountContext, environment: RuntimeEnvironment, writer: FencedWriter) async -> SearchFileHandle? {
        guard let opened = await Self.openSearchFile(context: context, environment: environment, writer: writer) else {
            return nil
        }
        let profile = context.role.connectionProfile
        let census = environment.resources
        let connect = { @Sendable (attachment: SearchFileAttachment) throws(StoreFailure) in
            try writer.searchConnection(attachment, profile: profile, census: census)
        }
        let writing = { @Sendable (attachment: SearchFileAttachment, onSearchCheckpoint: (@Sendable (Int64) -> Void)?) throws(StoreFailure) in
            try writer.searchFileConnection(attachment, profile: profile, census: census, onSearchCheckpoint: onSearchCheckpoint)
        }
        let state = OwnerSearchFileState(writer: writer, time: environment.time)
        let paths = context.store.paths
        do {
            let readers = try Self.searchReaders(of: opened.attachment, context: context, environment: environment)
            return SearchFileHandle(
                file: SearchFileHandle.File(attachment: opened.attachment, identity: opened.identity, readers: readers), connect: writing,
                renew: { reason in
                    let fresh = try await SearchFileOpening.replace(paths: paths, state: state, connect: connect, because: reason)
                    let readers = try Self.searchReaders(of: fresh.attachment, context: context, environment: environment)
                    return SearchFileHandle.File(attachment: fresh.attachment, identity: fresh.identity, readers: readers)
                })
        } catch {
            Log.ownership.notice("the search file's readers could not be opened; the account starts without it: \(cases: error)")
            return nil
        }
    }

    /// The search side's readers over `attachment`: two store readers with the file attached read-only.
    static func searchReaders(of attachment: SearchFileAttachment, context: AccountContext, environment: RuntimeEnvironment) throws
        -> ReaderPool
    {
        try ReaderPool(
            store: context.store, connections: try ReaderCount(2), profile: context.role.connectionProfile, sealing: context.sealing,
            census: environment.resources, searchFile: attachment)
    }

    /// Opens the account's search file for a search file owner at acquisition (`SearchFileOpening`): created at the
    /// first launch, found at the next, thrown away and created again when damaged or behind the store.
    /// A failure is logged and the account starts without it.
    private static func openSearchFile(context: AccountContext, environment: RuntimeEnvironment, writer: FencedWriter) async
        -> SearchFileOpening.Opened?
    {
        let profile = context.role.connectionProfile
        let census = environment.resources
        do {
            let opened = try await SearchFileOpening.open(
                paths: context.store.paths, state: OwnerSearchFileState(writer: writer, time: environment.time),
                connect: { attachment throws(StoreFailure) in try writer.searchConnection(attachment, profile: profile, census: census) })
            switch opened.outcome {
            case .opened: Log.ownership.info("search file opened")
            case .created: Log.ownership.notice("search file created")
            case .replaced: Log.ownership.notice("search file thrown away and created again")
            }
            return opened
        } catch {
            Log.ownership.notice("the search file could not be opened; the account starts without it: \(cases: error)")
            return nil
        }
    }

    /// A context without attention facts, for the runtime's own transactions, on the process's continuous clock.
    static func plainContext(_ time: TimeSource) -> CommitContext {
        let now = time.continuousNow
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

    /// The sync loop of one supervised run. It takes the proof that the lease built its helpers, which only
    /// `helpers(teardown:requested:)` hands out, so the lease cannot start the loop first: the loop's first request asks
    /// the server not to wait, and every subscription a helper follows must exist before that request's commit.
    func syncLoop(_ liveness: LivenessReporter, after _: HelpersBuilt) -> SyncLoop {
        SyncLoop(parts: { liveness in syncParts(liveness) }, stop: stop, stops: stops)
    }

    /// The sync engine's parts of one run: the watched sender and observer, the role's filter and presence, whether the
    /// person is at the Mac (`RuntimeEnvironment.attendance`), the attention-carrying commit contexts, the environment's
    /// backoff jitter and the machine's clock.
    func syncParts(_ liveness: LivenessReporter) -> SyncEngineParts {
        let paths = environment.paths
        let teardownCheck: @Sendable () -> Void =
            switch (context.role.behaviour, environment.boundaryYield) {
            case (.app, _), (.agent, .never): {}
            case (.agent, .atBoundaries): { [stop] in
                if case .running = RoleLock.isAppRunning(paths) {
                    stop.request(.requested)
                }
            }
            }
        return SyncEngineParts(
            store: context.store, writer: writer, readers: readers,
            sender: WatchedSender(base: context.sender, watchdog: watchdog, beforeRequest: teardownCheck), bytes: context.bytes,
            crypto: assembly.services.ingest, verification: assembly.services.verification, kinds: assembly.kinds, user: context.user, role: context.role.syncRole, time: environment.time,
            observer: SyncWatch(watchdog: watchdog, liveness: liveness, freshness: freshness), contexts: environment.attention.syncContexts,
            ephemeral: ephemeral, jitter: environment.syncJitter, activity: environment.activity, machine: environment.machine,
            absentRooms: context.access.dataCore.absentRooms,
            directAcceptance: context.access.dataCore.directAcceptance, census: environment.resources,
            attendance: environment.attendance)
    }

    /// The owner's background work: the intent engine, the deferred-job drain, the cross-signing readiness and the backup
    /// decision (EI 1.12; not in a guest owner, which has no cross-signing identity and no backup, PN 1.3.7), the server facts refresh (ES 1.2.5), the
    /// release of work an account restriction parked (CR-W0-17), the resource-limit health fact (CR-W6-16) and, in the
    /// app, the bootstrap, each returning when stopped or fenced. A yielding owner stops them with the reconciler's loop,
    /// before the last pass (backbone 3.3, 9.1): a stopped loop finishes the step or chunk in hand and starts nothing, so
    /// the last pass does not share the one reader and the writer with a backlog the next owner resumes from the store
    /// anyway.
    func workLoops(supervisor: LoopSupervisor) -> [@Sendable () async -> LoopEnd] {
        let writer = writer
        let readers = readers
        let feed = feed
        let kinds = assembly.kinds
        let jobs = assembly.jobs
        let conditions = conditions
        let time = environment.time
        let backoff = environment.syncJitter
        let contexts = environment.attention.workContexts
        let boundClock = environment.boundClock
        let role = context.role.drainRole
        let drainWakeups = drainWakeups
        let drainRecoveries = drainRecoveries
        let own = context.own
        let facts = factsParts
        let restrictions = context.restrictions
        let limits = context.limits
        let board = environment.board
        let resources = environment.resources
        let wire = wire
        var loops: [@Sendable () async -> LoopEnd] = [
            Self.supervised(supervisor) {
                IntentLoop {
                    IntentEngine(
                        writer: writer, readers: readers, feed: feed, kinds: kinds, conditions: conditions, time: time,
                        jitter: JitterSource { backoff.next() }, context: contexts, census: resources, wallClock: boundClock, wire: wire)
                }
            },
            Self.supervised(supervisor) {
                DrainLoop(
                    drain: {
                        JobDrain(writer: writer, readers: readers, jobs: jobs, role: role, time: time, context: contexts, recoveries: drainRecoveries)
                    }, wakeups: drainWakeups)
            },
            Self.supervised(supervisor) { ServerFactsLoop(parts: facts) },
            Self.supervised(supervisor) {
                RestrictionReleaseLoop(
                    probe: RestrictionProbe(writer: writer, readers: readers, feed: feed, kinds: kinds, context: contexts, time: time), watch: restrictions,
                    time: time)
            },
            Self.supervised(supervisor) { ResourceLimitReporting(watch: limits, board: board) },
            Self.supervised(supervisor) {
                FailingListRetriesLoop(
                    retries: FailingListRetries(creator: IntentCreator(kinds: kinds), writer: writer, readers: readers, feed: feed, time: time))
            },
        ]
        switch context.access {
        case .member:
            loops.append(
                Self.supervised(supervisor) {
                    CrossSigningReadinessLoop(
                        writer: writer, readers: readers, feed: feed, own: own, kinds: kinds, context: { Self.plainContext(time) })
                })
            loops.append(
                Self.supervised(supervisor) {
                    BackupDecisionLoop(writer: writer, readers: readers, feed: feed, own: own, context: { Self.plainContext(time) })
                })
            loops.append(
                Self.supervised(supervisor) {
                    BackupFetchRetriesLoop(
                        retries: BackupFetchRetries(creator: IntentCreator(kinds: kinds), writer: writer, readers: readers, feed: feed, time: time))
                })
            let backupSecret = BackupSecretAcquisition(
                own: own, creator: IntentCreator(kinds: kinds), writer: writer, readers: readers, feed: feed, time: time)
            loops.append(Self.supervised(supervisor) { BackupSecretAcquisitionLoop(acquisition: backupSecret) })
            let keyRequests = context.access.keyRequests
            let homeserver = context.homeserverClock
            loops.append(
                Self.supervised(supervisor) {
                    KeyRequestRetriesLoop(
                        retries: KeyRequestRetries(
                            device: own, creator: IntentCreator(kinds: kinds), policy: keyRequests, homeserver: homeserver, writer: writer,
                            readers: readers, feed: feed, time: time))
                })
        case .guest:
            break
        }
        if case .app = context.role.behaviour {
            let parts: @Sendable (LivenessReporter) -> SyncEngineParts = { liveness in syncParts(liveness) }
            let stop = stop
            loops.append(Self.supervised(supervisor) { BootstrapLoop(parts: parts, stop: stop, feed: feed) })
        }
        if let searchOwner, let searchFile {
            let work = SearchFileOwnerLoopParts(
                owner: searchOwner, handle: searchFile, readers: readers, storeState: OwnerSearchFileState(writer: writer, time: environment.time),
                feed: feed,
                clock: HomeserverReceiveClock(clock: context.homeserverClock),
                world: OwnerSearchMoveWorld(
                    account: context.key, attention: environment.attention, time: environment.time, power: environment.searchMovePower),
                activity: environment.time.activity)
            loops.append(Self.supervised(supervisor) { SearchFileOwnerLoop(parts: work) })
        }
        return loops
    }

    /// The server facts refresh of this lease (ES 1.2.5): the account's sender, on the process's awake clock, with the
    /// app's timer only in the app.
    private var factsParts: ServerFactsLoopParts {
        let time = environment.time
        let role: LaunchRole =
            switch context.role.behaviour {
            case .app: .app
            case .agent: .agent
            }
        return ServerFactsLoopParts(
            account: context.key, facts: ServerFactsJob(sender: context.sender, reads: context.access.factReads), writer: writer, readers: readers, role: role,
            conditions: processConditions, time: time, context: { Self.plainContext(time) })
    }

    /// The owner's other supervised loops (command import, the ledger's and verification's deadlines, the staged media
    /// sweep and the removal fold), each returning when stopped or fenced; they run until the last pass is done.
    func otherLoops(supervisor: LoopSupervisor) -> [@Sendable () async -> LoopEnd] {
        let importer = importer
        let importWakeups = importWakeups
        let ledgerDeadlines = ledgerDeadlines
        let verificationDeadlines = verificationDeadlines
        let stagedSweep = stagedSweep
        let feed = feed
        let time = environment.time
        let fold = RemovalFold(
            writer: writer, readers: readers, feed: feed,
            checkpointer: WALCheckpointer(writer: writer, profile: context.role.connectionProfile, census: environment.resources), time: time)
        return [
            Self.supervised(supervisor) { ImportLoop(importer: importer, wakeups: importWakeups) },
            Self.supervised(supervisor) { LedgerDeadlinesLoop(deadlines: ledgerDeadlines) },
            Self.supervised(supervisor) { VerificationDeadlinesLoop(deadlines: verificationDeadlines) },
            Self.supervised(supervisor) { StagedMediaSweepLoop(sweep: stagedSweep, feed: feed, imports: importer.passEnds, time: time) },
            Self.supervised(supervisor) { RemovalFoldLoop(fold: fold) },
        ]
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
    static func isFinalSegment(_ record: CommitRecord) -> Bool {
        if case .syncBatch(_, _, .final, _) = record.origin {
            return true
        }
        return false
    }
}

/// Whether the lease's first final segment committed.
enum FirstSegment: Sendable {
    /// Not yet.
    case awaiting
    /// Committed.
    case committed
}

/// The owner's token refresher, or why there is none.
package enum RefresherStanding: Sendable {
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

/// The store side of opening the search file and recording its move: the owner's writer, under the acquisition job.
private struct OwnerSearchFileState: SearchFileStateWriting {
    /// The owner's writer.
    let writer: FencedWriter
    /// The clock of the commit context.
    let time: TimeSource

    /// One write transaction of the owner's writer.
    func writeSearchState<Value: Sendable>(_ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value) async throws(StoreFailure) -> Value {
        try await writer.write(.job(OwnerParts.acquisitionJob, TraceID.random()), context: OwnerParts.plainContext(time), body).value
    }
}

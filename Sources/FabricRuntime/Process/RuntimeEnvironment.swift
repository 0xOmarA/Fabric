package import FabricAccount
package import FabricCore
package import FabricE2EE
package import FabricNotify
package import FabricRichText
package import FabricSearch
package import FabricStore
package import FabricSync
package import FabricWork

/// What one process's runtime is built from (backbone 10.3; PN 1.2.5): filled by the composition roots of the two
/// roles (`AppRole`, `AgentRole`), by `FabricHost` and by tests, so `ProcessRuntime` and every `AccountRuntime` it
/// builds are the same code in each role. The only role-specific behaviour is the role itself (priority, attention,
/// presence, drain policy) and the response routing.
package struct RuntimeEnvironment: Sendable {
    /// The role this process runs.
    package let role: RuntimeRole
    /// The data root.
    package let paths: FabricPaths
    /// The coordinator.
    package let network: RuntimeNetwork
    /// `registry.sqlite`.
    package let registry: AccountRegistry
    /// Where the process runtime reads its account set and the ownership coordinator each account's row: the registry
    /// in every composition root; a test names a source of its own to make reads fail (C15, CR-W9-17, CR-W13-163).
    package let accountSet: AccountSetReading
    /// The process's `CredentialSource`.
    package let credentials: CredentialStore
    /// The Keychain custody of the sealing keys.
    package let custodian: KeyCustodian
    /// This Mac's host UUID and boot session.
    package let host: any HostIdentitySource
    /// Reads a store's identity binding for the custody check.
    package let bindings: any BindingSource
    /// The cross-process wakeups.
    package let signals: any ProcessSignals
    /// Sleep, wake, session and path events.
    package let systemEvents: any SystemEvents
    /// The notification presenter of this bundle.
    package let presenter: any NotificationPresenter
    /// The one notification permission.
    package let authorization: AuthorizationMonitor
    /// The delivery-health model.
    package let board: HealthBoard
    /// The attention facts (`.none` in the agent).
    package let attention: AttentionSource
    /// Where the search move reads this Mac's power (`SearchMovePowerReading`).
    package let searchMovePower: SearchMovePowerReading
    /// Whether the person is at the Mac, as their presence shows it: judged from `attention`'s input idle time and the
    /// session's lock and sleep in a role that behaves as the app, `away` throughout in one that behaves as the
    /// background part (`PresenceAttendance`).
    package let attendance: PresenceAttendance
    /// The clocks.
    package let time: TimeSource
    /// Stamps every owner's sync receipts with the machine's clock (backbone 2.3, CR-W13-4), so the next owner's first
    /// response keeps an observation window: `MachineClock.system` in the host's boot session in every production
    /// composition root (`unavailable` when the boot session cannot be read, so an owner change starts `unobserved`), a
    /// manual clock's stamps (`MachineClock.manual`) in a host or a test on one.
    package let machine: MachineClock
    /// The clock every owner's intent connectivity bounds are judged on (`IntentBoundMark`): `machine` read once, when the
    /// environment is built, then the time `time`'s continuous clock moved since, so every reading of the process
    /// (the importer's marks, the engine's judgements) is on one clock; with the system clocks it is the machine's
    /// continuous clock since boot. This Mac's wall clock is read next to it for the check across a restart.
    package let boundClock: IntentWallClock
    /// How every submitter of the process stamps the commands it writes (`InboxStamp`, U-A-1): this build's stamp and
    /// `boundClock`, which the owner's importer compares and reads.
    package var commandStamping: CommandStamping {
        CommandStamping(build: build.bytes, clock: boundClock)
    }
    /// The backoff jitter of every owner's sync engine, intent engine and loop supervisor, and of the ownership
    /// coordinator's retry after a transient failure (backbone 4.6, 6.4; CR-W13-163): `random` in every composition
    /// root; a test that drives sync's backoff, an intent's retries, a supervised loop's restart or an acquisition's
    /// retry on its clock fixes it, so each delay is the exact one it advances by.
    package let syncJitter: SyncJitter
    /// The running build's identity (the registration stamp and `added_build`).
    package let build: BuildStamp
    /// Renders notification texts.
    package let renderer: NotificationTextRenderer
    /// Preview words (localised).
    package let vocabulary: ProjectionVocabulary
    /// Where decrypt-for-upload writes temporary plaintext.
    package let temporary: TemporaryPlaintextRoot
    /// Whether the delivered list survives rebuilds (PN 1.8.5).
    package let deliveredList: DeliveredListMode
    /// Confirms a lock holder before escalation (app only).
    package let probe: any HolderProbe
    /// Who this runtime is in lock holder records and the stores it creates or owns (backbone 3.1, 3.3): the process
    /// itself in every role, a member identity of its own for each runtime of an in-process test host rig.
    package let process: ProcessIdentity
    /// Which release's kinds and handlers every account registers: `current` in every composition root but
    /// `FabricHost`, which can stand in for the next release (BB-A30; CR-W10-3-1).
    package let registrations: RegistrationRelease
    /// The assertions held around each sync batch and reconciler pass: `ProcessInfo` activities in the agent (PN 1.2.4,
    /// App Nap), none elsewhere.
    package let activity: any ActivityAssertions
    /// Hears each safety pass: the agent's disk-build check (PN 1.4), nobody elsewhere.
    package let safetyPasses: any SafetyPassObserver
    /// The data migrations every account registers as jobs: `current` in every production composition root (DC 2.6).
    package let migrations: DataMigrationSet
    /// Sessions per `e2ee.salvageRetired` transaction (EI 1.11): `standard` (500) in every composition root; a crash
    /// test chooses fewer to kill a salvage at each of several chunk commits.
    package let salvageChunk: SalvageChunkSize
    /// Whether an agent owner yields at its own boundaries while a UI role holds `app.lock`: `atBoundaries` in every
    /// composition root, `never` only in the test host that ignores yields (PN 4.4).
    package let boundaryYield: BoundaryYield
    /// Watches each lease's owner components through weak references (PN 1.15, MP14): one census per environment, so
    /// every copy of the environment shares it; it counts its leases in `resources` (`leases.tracked`).
    package let census: LeaseCensus
    /// The process's resource census (backbone 6.4, CR-W13-27): live tasks, live counters and held-byte meters, read by
    /// leak and growth checks as exact differences. The composition root builds it over `time.activity` and gives the
    /// same instance to everything it builds, so every copy of the environment shares it and two compositions in one
    /// process never count each other's objects.
    package let resources: ResourceCensus
    /// The account creations running in this process (EI 1.9): every `AccountCreation` the process's sign-in builds
    /// registers in it, and no `CreationRecovery` run of the process touches one of them. One set per environment, so
    /// every copy of the environment shares it.
    package let creations = LiveCreations()
    /// The queue of work that decides about a stored guest (EI 1.9, 1.36): upgrade attempts, their recovery and member
    /// sign-ins of a guest's user. One queue per environment, so every copy of the environment shares it.
    package let guestUpgrades = GuestUpgradeQueue()
    /// Every account's typing and presence relay (`AccountEphemeral`): each lease attaches its maps to its account's
    /// relay, and the app's views read the relay, so they survive handovers. One set per environment, so every copy of
    /// the environment shares it.
    package let ephemeral = EphemeralRelays()
    /// Hears what each creation recovery of the app's launch resolved: the test host reports it, nobody else.
    package let creationRecoveries: any CreationRecoveryObserver
    /// Every account restriction the process's requests showed (CR-W12-72): each account's `AccountRestrictionWatch`
    /// signals into it, the process's `StoredLocks` keeps the locks in the registry, and the app's `RestrictionBoard`
    /// follows it. One per environment, so every copy of the environment shares it.
    package let restrictions = RestrictionReports()
    /// Every account's homeserver clock estimate (agent access 12.1): each account context registers its own, and the
    /// roots that run several episodes pass one book to all of them, so the process's other parts read the estimate of
    /// whichever context saw the newest `Date`.
    package let serverClocks: HomeserverClockBook
    /// Whether each owned account's arrival journal is written (agent access 8.2): read by the ownership coordinator at
    /// each acquisition and at every `agentAccessChanged`. No grants unless the root supplies the registry's.
    package let grantPresence: any AgentGrantPresence
    /// Where every owner reports its account's stream freshness (ES 1.8.3, CR-W13-164): the app's `FreshnessBoard`,
    /// which the window's lists and timelines read; nobody in the agent, the test host and tests of other parts.
    package let freshness: any FreshnessReporting
    /// When the launch's sweep of ended processes' decrypted files starts: at once in every composition root; a test
    /// holds it open to show that nothing of an account's ownership waits for it.
    package let plaintextSweep: PlaintextSweepStart
    /// The message search engines of this process, from the switch its root read once at launch
    /// (`SearchEngineChoice`, `docs/research/search-spec-proposal.md#the-search-engine-contract`): every account's message search comes from here.
    package let search: MessageSearchEngines
    /// Whether each owned account's history is synced: the launch's choice (`HistoryFetchChoice.shipped`, on, in
    /// production); off in an environment a test builds unless it chose otherwise.
    package let historyFetch: HistoryFetchChoice
    /// Whether the connection is limited, for the history sync (`HistoryFetchNetwork`): the app's path monitor, never
    /// limited where none is given.
    package let historyPower: any HistoryFetchPower
    package let historyDisk: (any HistoryFetchDisk)?
    package let historyNetwork: any HistoryFetchNetwork

    /// An environment from its parts; `registrations` and `migrations` stay `current` unless a test host or a suite
    /// bundle chooses otherwise, `activity` and `safetyPasses` do nothing unless the agent's root supplies them,
    /// `boundaryYield` stays `atBoundaries` unless the test host ignores yields, the account set is read from
    /// `registry` unless a test names another source, sync's jitter stays `random` unless a test fixes it, receipts
    /// are stamped with the machine's clock in `host`'s boot session unless a root on a manual clock names its own,
    /// `process` is this process unless a test host rig names a member of its own, and nobody hears the accounts'
    /// freshness unless the root draws a window (the app passes its board). Message search uses the engine every
    /// production build ships (`SearchEngineChoice.shipped`) unless the root read another choice at launch. The app's
    /// presence attendance follows the Mac's own lock and sleep unless `attendanceSession` says a test copy's stand-in
    /// person decides. The history fetch for search stays off unless `historyFetch` turns it on. `resources` has no
    /// default: the root builds it over `time.activity` and hands the same census to the parts it builds first.
    package init(
        role: RuntimeRole, paths: FabricPaths, network: RuntimeNetwork, registry: AccountRegistry, credentials: CredentialStore,
        custodian: KeyCustodian, host: any HostIdentitySource, bindings: any BindingSource, signals: any ProcessSignals,
        systemEvents: any SystemEvents, presenter: any NotificationPresenter, authorization: AuthorizationMonitor, board: HealthBoard,
        attention: AttentionSource, time: TimeSource, build: BuildStamp, renderer: NotificationTextRenderer, vocabulary: ProjectionVocabulary,
        temporary: TemporaryPlaintextRoot, deliveredList: DeliveredListMode, probe: any HolderProbe,
        resources: ResourceCensus, registrations: RegistrationRelease = .current, activity: any ActivityAssertions = NoActivityAssertions(),
        safetyPasses: any SafetyPassObserver = NoSafetyPassObserver(), migrations: DataMigrationSet = .current,
        boundaryYield: BoundaryYield = .atBoundaries, accountSet: AccountSetReading = .fromRegistry,
        creationRecoveries: any CreationRecoveryObserver = NoCreationRecoveryObserver(), syncJitter: SyncJitter = .random,
        machine: MachineStamping = .hostBootSession, process: ProcessIdentity = .current, salvageChunk: SalvageChunkSize = .standard,
        serverClocks: HomeserverClockBook = HomeserverClockBook(), grantPresence: any AgentGrantPresence = NoAgentGrants(),
        freshness: any FreshnessReporting = NoFreshnessReporting(), plaintextSweep: PlaintextSweepStart = .atLaunch,
        attendanceSession: AttendanceSession = .followed, search: MessageSearchEngines = MessageSearchEngines(choice: .shipped),
        historyFetch: HistoryFetchChoice = .suiteDefault, searchMovePower: SearchMovePowerReading = .system,
        historyNetwork: any HistoryFetchNetwork = UnlimitedHistoryFetchNetwork(),
        historyPower: any HistoryFetchPower = SystemHistoryFetchPower(), historyDisk: (any HistoryFetchDisk)? = nil
    ) {
        self.search = search
        self.historyFetch = historyFetch
        self.searchMovePower = searchMovePower
        self.historyPower = historyPower
        self.historyDisk = historyDisk
        self.historyNetwork = historyNetwork
        self.plaintextSweep = plaintextSweep
        self.serverClocks = serverClocks
        self.grantPresence = grantPresence
        self.freshness = freshness
        self.salvageChunk = salvageChunk
        self.role = role
        self.paths = paths
        self.network = network
        self.registry = registry
        self.credentials = credentials
        self.custodian = custodian
        self.host = host
        self.bindings = bindings
        self.signals = signals
        self.systemEvents = systemEvents
        self.presenter = presenter
        self.authorization = authorization
        self.board = board
        self.attention = attention
        switch role.behaviour {
        case .app: attendance = PresenceAttendance(input: attention.idleSource, session: attendanceSession)
        case .agent: attendance = .fixed(.away)
        }
        self.time = time
        self.build = build
        self.renderer = renderer
        self.vocabulary = vocabulary
        self.temporary = temporary
        self.deliveredList = deliveredList
        self.probe = probe
        self.process = process
        self.resources = resources
        census = LeaseCensus(resources: resources)
        self.registrations = registrations
        self.activity = activity
        self.safetyPasses = safetyPasses
        self.migrations = migrations
        self.boundaryYield = boundaryYield
        self.accountSet = accountSet
        self.creationRecoveries = creationRecoveries
        self.syncJitter = syncJitter
        self.machine = machine.clock(host: host)
        boundClock = Self.boundClock(self.machine, time: time)
    }

    /// `machine` read at the current instant of `time`, then moved by `time`'s continuous clock.
    static func boundClock(_ machine: MachineClock, time: TimeSource) -> IntentWallClock {
        let origin = time.continuousNow
        let anchor = machine.stamp(origin)
        return IntentWallClock {
            let machineTime: BoundMachineTime? =
                switch anchor {
                case .machine(let receipt):
                    BoundMachineTime(boot: receipt.bootSession, sinceBoot: .nanoseconds(receipt.nanoseconds) + origin.duration(to: time.continuousNow))
                case .unstamped: nil
                }
            return BoundReading(machine: machineTime, wall: time.mac.now())
        }
    }

    /// The creation recovery of this process (EI 1.9): the app's registry and Keychain custody, skipping the creations
    /// running in this process.
    package var creationRecovery: CreationRecovery {
        CreationRecovery(registry: registry, custodian: custodian, paths: paths, profile: role.connectionProfile, live: creations)
    }

    /// The source the process runtime reads its account set from, and the ownership coordinator each account's row.
    package var accountSetSource: any AccountSetSource {
        switch accountSet {
        case .fromRegistry: registry
        case .through(let source): source
        }
    }
}

/// When a process runtime's launch sweep of ended processes' decrypted files starts (`ProcessRuntime.run`), which runs
/// beside the account loop, never in front of it.
package struct PlaintextSweepStart: Sendable {
    /// Notified when the sweep may start; nil: it starts at once.
    private let release: WakeSignal?

    /// The sweep starts as the process runtime runs: every composition root.
    package static let atLaunch = PlaintextSweepStart(release: nil)

    /// The sweep starts once `release` is notified: a test that holds it open, as a temporary folder of tens of thousands
    /// of entries does on a person's Mac for seconds.
    package static func after(_ release: WakeSignal) -> PlaintextSweepStart {
        PlaintextSweepStart(release: release)
    }

    /// Returns once the sweep may start.
    func wait() async {
        await release?.wait(since: 0)
    }
}

/// Which machine clock an environment stamps sync receipts with (backbone 2.3, CR-W13-4, CR-W13-37).
package enum MachineStamping: Sendable {
    /// The machine's raw monotonic clock in the boot session `host` reads, read once when the environment is built:
    /// every production composition root. A boot session that cannot be read stamps nothing.
    case hostBootSession
    /// A clock the composition root built: `MachineClock.manual(epoch:bootSession:)` in a host or a test on a manual
    /// clock, so receipts move only when the test moves time.
    case clock(MachineClock)

    /// The clock this choice names for an environment over `host`.
    func clock(host: any HostIdentitySource) -> MachineClock {
        switch self {
        case .hostBootSession:
            guard let boot = try? host.bootSession() else {
                return .unavailable
            }
            return .system(bootSession: boot.bytes)
        case .clock(let clock):
            return clock
        }
    }
}

/// Hears what the launch's creation recovery resolved (EI 1.9), so the test host can report it as an event.
package protocol CreationRecoveryObserver: Sendable {
    /// The recovery before the first acquisition resolved `resolutions` (empty on almost every launch).
    func recovered(_ resolutions: [CreationResolution]) async
}

/// Nobody listens: every production composition root.
package struct NoCreationRecoveryObserver: CreationRecoveryObserver {
    /// The value.
    package init() {}

    /// Does nothing.
    package func recovered(_ resolutions: [CreationResolution]) async {}
}

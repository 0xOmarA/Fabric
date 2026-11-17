internal import FabricAccount
internal import FabricCore
internal import FabricJSON
internal import FabricNet
internal import FabricNotify
internal import FabricRichText
internal import FabricRuntime
internal import FabricStore
internal import FabricStringsBase
internal import FabricSync
internal import FabricTestDoubles
internal import Foundation

/// Everything one host process is composed from (backbone 10.3; PN 4.4): the same `RuntimeEnvironment` the roles
/// fill, with the test doubles the system suites need in place of the platform's adapters.
///
/// | Part | Host | Role |
/// |---|---|---|
/// | Keychain | `HostKeychain`, one file per root | `SystemKeychain` |
/// | Process signals | the platform's (`HostPlatform`): `HostSignals` over `DistributedNotificationCenter`, scoped to the root, or relayed as events and control lines (`--signals relay`), in a process | `DistributedProcessSignals` |
/// | Presenter | `RecordingPresenter` over the root's shared notification center | `UserNotificationPresenter` |
/// | System events, input idle | control lines | `WorkspaceSystemEvents`, `SystemInputIdle` |
/// | Clocks | `HostTime`: one manual source moved by `advanceClock` (`--clock manual`), or the system clocks | the system clocks |
/// | Lock holder probe | the platform's: `HostHolderProbe` (app), from the process table, in a process | `RunningProcessProbe` |
/// | Process identity | the platform's: `ProcessIdentity.current` in a process, a member's own in a rig | `ProcessIdentity.current` |
/// | Activity assertions | `HostActivity`: each sync batch and reconciler pass reported as `activity` events | `ProcessActivityAssertions` (agent), none (app) |
/// | Backoff jitter of sync, intents and loop restarts | `HostTime.syncJitter`: the full delay on a manual clock, random on the system clocks | random |
///
/// Every part takes its time from `HostTime.source`: the coordinator's deadlines, the custodian, the idle source, the
/// receipts and the runtime. On a manual clock a request's deadline therefore fires only when a test advances the host,
/// and the coordinator's real-time backstops are off (`CoordinatorBackstops.following`), so a server that holds a
/// request holds it until the test moves time past its deadline.
struct HostEnvironment: Sendable {
    /// The command line.
    let options: HostOptions
    /// The parts a process and a rig member differ in.
    let platform: HostPlatform
    /// The data root.
    let paths: FabricPaths
    /// The shared keychain.
    let keychain: HostKeychain
    /// The Keychain namespace of host items.
    let namespace: KeychainNamespace
    /// The custodian over the shared keychain.
    let custodian: KeyCustodian
    /// The signals, looped back to this process.
    let signals: LoopbackSignals
    /// The signals of the other hosts of the root, as they arrive (the runtime forwards them into `signals` only while
    /// it runs, so a dormant agent host listens here): the platform's.
    let platformSignals: any HostSignalPort
    /// The background-delivery preference in `registry.sqlite` (PN 1.2.3): the app host writes it, the agent host's
    /// standing reads it.
    let preferences: DevicePreferences
    /// `registry.sqlite`.
    let registry: AccountRegistry
    /// The pending server logouts.
    let logouts: PendingServerLogouts
    /// The request coordinator.
    let coordinator: RequestCoordinator
    /// The coordinator's exchanges on the wire (`net.inFlight` of the host's census), which every answer states and
    /// `settle` awaits.
    let exchanges: LiveCounter
    /// The root's one notification center.
    let center: SharedNotificationCenter
    /// This host's recording presenter over it.
    let presenter: RecordingPresenter
    /// The presenter the runtime posts through: the recording presenter, reported as events and failed on request.
    let reportedPresenter: HostPresenter
    /// The host's clocks.
    let time: HostTime
    /// The system-wide input idle time.
    let idle: HostInputIdle
    /// The operating-system events.
    let events: HostSystemEvents
    /// The attention facts (published only by an app host).
    let attention: AttentionSource
    /// `agent.sqlite`.
    let agentStore: AgentStatusStore
    /// The app host's `ui.sqlite`, absent in an agent host.
    let uiState: HostUIStateFile?
    /// The environment the runtime is built over.
    let runtime: RuntimeEnvironment

    /// The keychain file of a root.
    static func keychainFile(of paths: FabricPaths) -> URL {
        paths.root.appending(path: "host-keychain.json", directoryHint: .notDirectory)
    }

    /// Builds the environment of `options` on `platform` (`HostPlatform.process` in a `FabricHost` process, a rig's for
    /// a member), reporting presenter calls to `output`, its requests going out through the transport `wire` makes over
    /// the host's census: the system's URL loading in the process, an in-process homeserver's transport in
    /// FabricHostTests.
    static func build(
        _ options: HostOptions, platform: HostPlatform, output: HostOutput,
        wire: @Sendable (ResourceCensus) -> any HTTPTransport = { systemTransport(appVersion: "fabric-host", census: $0) }
    ) async throws(HostStartFailure) -> HostEnvironment {
        let paths = options.paths
        do {
            try FileManager.default.createDirectory(at: paths.root, withIntermediateDirectories: true)
        } catch {
            throw .root(String(describing: error))
        }
        let time = await HostTime.start(options.clock)
        // A rig member is built inside its crash world (`CrashPoints.scope`), and the files every member shares refuse
        // that world's calls once it is dead; a process has no scope, and the kernel ends it.
        let world = CrashPoints.scope
        let keychain = HostKeychain(file: keychainFile(of: paths), output: output, world: world)
        let namespace = KeychainNamespace.testRun("host")
        let custodian = KeyCustodian(backend: keychain, namespace: namespace, time: time.source)
        let platformSignals = platform.signals
        let signals = LoopbackSignals(platform: platformSignals)
        let profile = RuntimeRole.host(options.role.behaviour, syncs: options.storeSyncs).connectionProfile
        let registry: AccountRegistry
        let logouts: PendingServerLogouts
        let agentStore: AgentStatusStore
        do throws(RegistryFailure) {
            registry = try await AccountRegistry.open(paths, writer: options.role.registryWriter, profile: profile, signals: signals)
            logouts = try await PendingServerLogouts.open(paths, profile: profile)
        } catch {
            throw .registry(error)
        }
        let uiState: HostUIStateFile?
        let preferences: DevicePreferences
        do throws(StoreFailure) {
            preferences = try await DevicePreferences.open(paths, profile: profile, signals: signals)
        } catch {
            throw .preferences(error)
        }
        do throws(StoreFailure) {
            agentStore = try await AgentStatusStore.open(paths, profile: profile)
            switch options.role {
            case .app: uiState = try await HostUIState.open(paths, syncs: options.storeSyncs)
            case .agent: uiState = nil
            }
        } catch {
            throw .agentStore(error)
        }
        let credentials = CredentialStore(registry: registry)
        let census = ResourceCensus(activity: time.source.activity)
        let coordinator = RequestCoordinator(
            configuration: CoordinatorConfiguration(
                accounts: HostEndpoints(registry: registry, choice: options.homeserver), credentials: credentials,
                transport: wire(census), time: time.source, spill: .accounts(paths), census: census))
        let idle = HostInputIdle(clock: OpenedClock.suspending(of: time.source))
        let machine = HostMachine(system: HostIdentity(), boot: options.bootSession)
        let events = HostSystemEvents()
        let center = SharedNotificationCenter(file: options.notificationCenter, world: world)
        let presenter = RecordingPresenter(center: center, build: options.build, label: options.role.name, listing: options.deliveredList)
        let reported = HostPresenter(base: presenter, output: output, role: options.role)
        if case .set(let value) = options.authorization {
            do throws(CenterJournalError) {
                try center.setAuthorization(value)
            } catch {
                throw .notificationCenter
            }
        }
        let board = HealthBoard()
        let attention = AttentionSource(idle: idle, time: time.source)
        let runtime = RuntimeEnvironment(
            role: .host(options.role.behaviour, syncs: options.storeSyncs), paths: paths, network: RuntimeNetwork(coordinator: coordinator), registry: registry,
            credentials: credentials, custodian: custodian, host: machine,
            bindings: StoreBindingReader(profile: profile), signals: signals, systemEvents: events, presenter: reported,
            authorization: AuthorizationMonitor(presenter: reported, role: options.role.authorizationRole, presence: idle, time: time.source, sink: board),
            board: board, attention: attention, time: time.source, build: options.build,
            renderer: NotificationTextRenderer(resolver: L10nResolver(translations: [:])),
            vocabulary: ProjectionVocabulary(spoiler: "spoiler", hiddenSpoiler: "hidden spoiler", quote: "quote", codeBlock: "code", listItem: "item"),
            temporary: TemporaryPlaintextRoot(url: paths.root.appending(path: "host-plaintext", directoryHint: .isDirectory)),
            deliveredList: options.deliveredList, probe: platform.probe,
            resources: census,
            registrations: options.registrations, activity: HostActivity(output: output), boundaryYield: options.yieldRequests.boundaryYield,
            creationRecoveries: HostCreationRecoveries(output: output), syncJitter: time.syncJitter, machine: time.stamping(host: machine),
            process: platform.process, grantPresence: RegistryGrantPresence(paths: paths, profile: profile))
        return HostEnvironment(
            options: options, platform: platform, paths: paths, keychain: keychain, namespace: namespace, custodian: custodian, signals: signals,
            platformSignals: platformSignals, preferences: preferences, registry: registry, logouts: logouts, coordinator: coordinator,
            exchanges: census.counter(CensusName("net.inFlight")),
            center: center, presenter: presenter, reportedPresenter: reported, time: time, idle: idle, events: events, attention: attention,
            agentStore: agentStore, uiState: uiState, runtime: runtime)
    }

    /// The quiescence of a host on a manual clock; `nil` on the system clocks, which no control line moves or settles.
    var quiescence: HostQuiescence? {
        switch time {
        case .manual(let manual, _): HostQuiescence(time: manual, exchanges: exchanges)
        case .system: nil
        }
    }

    /// How `agent.sqlite` opened.
    var agentStatusOpening: CrashSafeOpening {
        switch agentStore.opening {
        case .opened: .opened
        case .recreated: .recreated
        }
    }

    /// How this host uses `agent.sqlite`: the agent writes its rows, the app reads the agent's yield liveness.
    var agentStatus: AgentStatusAccess {
        switch options.role {
        case .app: .reading(agentStore)
        case .agent: .writing(agentStore)
        }
    }
}

extension HostRole {
    /// The runtime behaviour.
    var behaviour: RoleBehaviour {
        switch self {
        case .app: .app
        case .agent: .agent
        }
    }

    /// The registry writer: the app may sign in and log out, the agent only what EI lets it.
    var registryWriter: RegistryWriter {
        switch self {
        case .app: .app
        case .agent: .agent
        }
    }

    /// How the role confirms a lock holder before escalating a yield: the app host from the process table, reporting
    /// each answer to `output`, the agent host never (it never escalates).
    func holderProbe(output: HostOutput) -> any HolderProbe {
        switch self {
        case .app: HostHolderProbe(output: output)
        case .agent: NoHolderProbe()
        }
    }

    /// The permission monitor's role.
    var authorizationRole: AuthorizationRole {
        switch self {
        case .app: .interface
        case .agent: .headless
        }
    }
}

/// Reports the app host's launch recovery (EI 1.9) as one `creationRecovery` event: `{"resolutions": [{"account",
/// "outcome"}]}`, `outcome` being `finished`, `undone`, `leftRunning`, `leftUnreadable`, `notCreating` or `failed`.
struct HostCreationRecoveries: CreationRecoveryObserver {
    /// Where the event goes.
    let output: HostOutput

    /// Reports `resolutions`.
    func recovered(_ resolutions: [CreationResolution]) async {
        let entries: [JSONValue] = resolutions.map { resolution in
            let outcome: String =
                switch resolution.outcome {
                case .finished: "finished"
                case .undone: "undone"
                case .left(.running): "leftRunning"
                case .left(.storeUnreadable): "leftUnreadable"
                case .notCreating: "notCreating"
                case .failed: "failed"
                }
            return ["account": .string(resolution.account.rawValue), "outcome": .string(outcome)]
        }
        output.event("creationRecovery", JSONObject(members: [JSONObject.Member(key: "resolutions", value: .array(entries))]))
    }
}

/// Why a host could not start.
enum HostStartFailure: Error, Sendable {
    /// The root folder could not be created.
    case root(String)
    /// `registry.sqlite` or the pending logouts could not be opened.
    case registry(RegistryFailure)
    /// `agent.sqlite` or `ui.sqlite` could not be opened.
    case agentStore(StoreFailure)
    /// The device preferences of `registry.sqlite` could not be opened.
    case preferences(StoreFailure)
    /// The shared notification center could not be written.
    case notificationCenter
    /// Another host of the same role holds the role's lock.
    case roleLockHeld
    /// The role's lock file could not be opened or locked.
    case roleLock(errno: Int32)
    /// The runtime could not be composed.
    case composition(CompositionFailure)
}

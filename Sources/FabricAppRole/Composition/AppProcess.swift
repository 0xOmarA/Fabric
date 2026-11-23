package import FabricAccount
package import FabricCore
package import FabricNet
internal import FabricNotify
package import FabricPresentation
internal import FabricRichText
package import FabricRuntime
internal import FabricStore
internal import FabricStrings
internal import FabricSync
package import FabricUI
internal import os

/// The app role's process-long parts (backbone 10.3; ES 1.9, PN 1.13): the registry as the app's writer, the device
/// preference, the pending server logouts, `agent.sqlite` (read: the agent's status, yield liveness and activation
/// requests), `ui.sqlite`, and the `ProcessRuntime` in role `.app` built over them, constructed but not run.
///
/// Opening makes no request and no decryption: the runtime's `run()`, which starts ownership, sync and jobs, is called
/// only after the first frame (ES 1.9 step 5, C83), and nothing before it reads the network.
///
/// ```swift
/// let process = try await AppProcess.open(system)
/// group.addTask { await process.runtime.run() }      // after the first frame
/// ```
nonisolated package struct AppProcess: Sendable {
    /// The operating-system parts.
    package let system: AppSystem
    /// The process signals, looped back to this process.
    package let signals: LoopbackSignals
    /// `registry.sqlite`, opened as the app's writer.
    package let registry: AccountRegistry
    /// The background-delivery preference and the registration stamp.
    package let preferences: DevicePreferences
    /// The server logouts the journal still owes.
    package let logouts: PendingServerLogouts
    /// `agent.sqlite`.
    package let agentStore: AgentStatusStore
    /// `ui.sqlite`.
    package let uiState: UIStateFile
    /// The composer's drafts in `ui.sqlite`, each sealed with its own account's key (the custodian's), whichever account
    /// the window shows.
    package let drafts: DraftStore
    /// The environment the runtime is built from.
    package let environment: RuntimeEnvironment
    /// The runtime, not yet running.
    package let runtime: ProcessRuntime
    /// The decoding every account's media repository shares.
    package let media: SharedMedia
    /// The request coordinator's transfer board as the window's timelines read it: the live counts of the echoes'
    /// uploads (ES 1.3.8, DESIGN 3.12.1).
    package let uploads: BoardUploadProgress
    /// The transfer board as viewers read their downloads.
    package let downloads: BoardDownloadProgress
    /// The one restriction board of the composition (CR-W12-72): every session model and health banner reads it. It
    /// starts from the registry's stored locks, read here before the first frame.
    package let restrictions: RestrictionBoard
    /// The one freshness board of the composition (ES 1.8.3, CR-W13-164): the runtime's environment reports every owned
    /// account's stream freshness to it (`RuntimeEnvironment.freshness`), the composition seeds each opened account
    /// from its store, and every room list and timeline reads it.
    package let freshness: FreshnessBoard
    /// The runtime's restriction reports, subscribed before the runtime runs, which the composition hands to the board
    /// (`followRestrictions()`) while the runtime runs.
    private let restrictionSignals: TrackedStream<AccountRestrictionSignal>

    /// Opens the process-long parts of `system` and builds the runtime over them.
    package static func open(_ system: AppSystem) async throws(AppCompositionFailure) -> AppProcess {
        let signals = LoopbackSignals(platform: system.platformSignals)
        let registry: AccountRegistry
        let logouts: PendingServerLogouts
        do throws(RegistryFailure) {
            let modules: SchemaModuleSet
            do {
                modules = try SchemaModuleSet.registryWithDevicePreference
            } catch {
                throw RegistryFailure.store(.constraint(ConstraintName(kind: .storeInvariant, detail: "registry module set: \(error)")))
            }
            registry = try await AccountRegistry.open(system.paths, writer: .app, profile: .app, signals: signals, modules: modules)
            logouts = try await PendingServerLogouts.open(system.paths, profile: .app)
        } catch {
            throw .registry(error)
        }
        let preferences: DevicePreferences
        let agentStore: AgentStatusStore
        let uiState: UIStateFile
        do throws(StoreFailure) {
            preferences = try await DevicePreferences.open(system.paths, profile: .app, signals: signals)
            agentStore = try await AgentStatusStore.open(system.paths, profile: .app)
            uiState = try await UIStateFile.open(system.paths)
        } catch {
            throw .store(error)
        }
        let freshness = FreshnessBoard()
        let credentials = CredentialStore(registry: registry)
        let coordinator = Self.coordinator(system: system, registry: registry, credentials: credentials)
        let environment = Self.environment(
            system: system, signals: signals, registry: registry, credentials: credentials, coordinator: coordinator, freshness: freshness)
        let restrictionSignals = environment.restrictions.signals()
        let restrictions = RestrictionBoard(stored: await Self.storedLocks(in: registry))
        let runtime: ProcessRuntime
        do {
            runtime = try ProcessRuntime(environment: environment, agentStatus: .reading(agentStore), logouts: logouts)
        } catch {
            throw .runtime(error)
        }
        return AppProcess(
            system: system, signals: signals, registry: registry, preferences: preferences, logouts: logouts, agentStore: agentStore,
            uiState: uiState, drafts: DraftStore(database: uiState.database, keys: Self.draftKeys(of: environment.custodian)), environment: environment, runtime: runtime, media: SharedMedia(census: environment.resources),
            uploads: BoardUploadProgress(board: coordinator.progress), downloads: BoardDownloadProgress(board: coordinator.progress),
            restrictions: restrictions, freshness: freshness,
            restrictionSignals: restrictionSignals)
    }

    /// The sealing keys of the drafts: each account's own, as its store's (`KeyCustodian.sealingKey(for:)`).
    private static func draftKeys(of custodian: KeyCustodian) -> DraftSealingKeys {
        DraftSealingKeys { account in custodian.sealingKey(for: account) }
    }

    /// Hands the runtime's restriction reports to the board until the calling task is cancelled.
    package func followRestrictions() async {
        await restrictions.follow(restrictionSignals)
    }

    /// The locks the registry stores; a registry that cannot be read is taken as storing none, which each account's
    /// first refused request corrects.
    private static func storedLocks(in registry: AccountRegistry) async -> [AccountKey: AccountLock] {
        do throws(RegistryFailure) {
            return try await registry.locks()
        } catch {
            Log.launch.error("the stored account locks could not be read: \(cases: error)")
            return [:]
        }
    }

    /// The accounts the window can show, for a reading that only displays them (the Dock's badge, Settings' list, the quit
    /// sheet): a registry that cannot be read is logged and said (`unreadable`), never read as no account, so each reader
    /// keeps the accounts it last read and says the list cannot be read. Anything that decides an account is signed out
    /// reads `signedInAccounts()`, which throws when the registry cannot be read.
    package func listedAccounts() async -> AccountsReading {
        do throws(RegistryFailure) {
            return .listed(try await signedInAccounts())
        } catch {
            Log.launch.error("the registry could not be read for the accounts shown: \(cases: error)")
            return .unreadable
        }
    }

    /// What Settings says about server sign-outs (`PendingServerLogouts.signOutNotices`): the ones Fabric keeps trying, and
    /// the ones it stopped, could not try or cannot end from this Mac until dismissed; none while the registry cannot be
    /// read, which is logged.
    package func signOutNotices() async -> [SignOutNotice] {
        do {
            return try await logouts.signOutNotices(among: try await registry.accounts())
        } catch {
            Log.launch.error("the sign-outs the server has not confirmed could not be read: \(cases: error)")
            return []
        }
    }

    /// The accounts the window can show: `active` or `softLoggedOut` in the registry, in registry order; a registry that
    /// cannot be read throws, so no one takes it as "no account is signed in".
    package func signedInAccounts() async throws(RegistryFailure) -> [RegisteredAccount] {
        Self.signedIn(try await registry.accounts())
    }

    /// The accounts of `rows` (the registry's) the window can show: `active` or `softLoggedOut`, in their order.
    package static func signedIn(_ rows: [RegisteredAccount]) -> [RegisteredAccount] {
        rows.filter { row in
            switch row.stage {
            case .active, .softLoggedOut: true
            case .creating, .retired, .loggingOut, .unknown: false
            }
        }
    }

    /// The process's one request coordinator, over the registry's homeservers, `credentials` and the system's transport.
    /// Its retries draw their jitter from the system's source, as sync's and the intents' do: random in the app, fixed in
    /// a test composition, so a retry a test waits through is exactly as long every run.
    private static func coordinator(system: AppSystem, registry: AccountRegistry, credentials: CredentialStore) -> RequestCoordinator {
        let jitter = system.syncJitter
        return RequestCoordinator(
            configuration: CoordinatorConfiguration(
                accounts: RegistryHomeservers(registry: registry), credentials: credentials, transport: system.transport, time: system.time,
                receipts: system.time, jitter: JitterSource { jitter.next() }, backstops: .following(system.time), spill: .accounts(system.paths),
                census: system.census))
    }

    /// The runtime's environment in role `.app` over `coordinator` and the `credentials` it reads: the same
    /// `RuntimeEnvironment` the agent and the test host fill, with the app's attention source, the holder probe for the
    /// escalation and `freshness`, the board every owner reports its stream's freshness to.
    private static func environment(
        system: AppSystem, signals: LoopbackSignals, registry: AccountRegistry, credentials: CredentialStore, coordinator: RequestCoordinator,
        freshness: FreshnessBoard
    ) -> RuntimeEnvironment {
        let board = HealthBoard()
        return RuntimeEnvironment(
            role: .app, paths: system.paths, network: RuntimeNetwork(coordinator: coordinator), registry: registry, credentials: credentials,
            custodian: KeyCustodian(backend: system.keychain, namespace: system.namespace, time: system.time), host: system.host,
            bindings: StoreBindingReader(profile: .app), signals: signals, systemEvents: system.systemEvents, presenter: system.presenter,
            authorization: AuthorizationMonitor(presenter: system.presenter, role: .interface, presence: system.inputIdle, time: system.time, sink: board),
            board: board, attention: AttentionSource(idle: system.inputIdle, time: system.time), time: system.time, build: system.build,
            renderer: NotificationTextRenderer(resolver: .main), vocabulary: vocabulary, temporary: system.temporary,
            deliveredList: .shared, probe: system.probe, resources: system.census,
            migrations: system.migrations, syncJitter: system.syncJitter,
            grantPresence: RegistryGrantPresence(paths: system.paths, profile: .app), freshness: freshness,
            plaintextSweep: system.plaintextSweep, attendanceSession: system.attendanceSession, search: system.search, historyFetch: system.historyFetch,
            historyNetwork: system.historyNetwork)
    }

    /// The localised words projections insert into previews and notification texts.
    private static var vocabulary: ProjectionVocabulary {
        ProjectionVocabulary(
            spoiler: L10n.a11ySpoiler(), hiddenSpoiler: L10n.a11yHiddenSpoiler(), quote: L10n.a11yQuote(), codeBlock: L10n.a11yCodeBlock(),
            listItem: L10n.a11yListItem())
    }
}

/// Where each account's requests go: the homeserver of its registry row (`AccountEndpoints`).
nonisolated package struct RegistryHomeservers: AccountEndpoints {
    /// The registry.
    private let registry: AccountRegistry

    /// Endpoints over `registry`.
    package init(registry: AccountRegistry) {
        self.registry = registry
    }

    /// The homeserver of `account`; `notRegistered` only when the registry says its row is gone, and `unreadable` while
    /// the registry cannot be read, which says nothing about the account.
    package func homeserver(of account: AccountKey) async -> HomeserverLookup {
        do {
            switch try await registry.account(account) {
            case .found(let row): return .found(row.homeserver)
            case .confirmedAbsent: return .notRegistered
            }
        } catch {
            return .unreadable
        }
    }
}

/// The registry's signed-in accounts for a reading that only displays them (`AppProcess.listedAccounts()`).
nonisolated package enum AccountsReading: Sendable, Equatable {
    /// The accounts, in the registry's order.
    case listed([RegisteredAccount])
    /// The registry cannot be read now: whatever was read last still stands, and the list is said to be unreadable.
    case unreadable

    /// The accounts read, nil while the registry cannot be read.
    package var accounts: [RegisteredAccount]? {
        switch self {
        case .listed(let rows): rows
        case .unreadable: nil
        }
    }
}

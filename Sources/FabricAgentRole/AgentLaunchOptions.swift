package import FabricAccount
package import FabricCore
package import FabricPlatform
package import FabricSearch
package import Foundation

/// The agent role's launch settings: the clocks the composition root chose, and the test-suite settings the role
/// honours after dispatch (backbone 1.4.1 "Test-suite arguments"), read only in a bundle that `scripts/bundle.sh`
/// assembled for a test suite (its `Info.plist` carries `FabricTestSuite`); a production bundle ignores every one of
/// them and runs on its channel's data root and Keychain namespace.
///
/// The clocks are never an environment setting: `AgentRole` passes `TimeSource.system`, and a test that composes the
/// role's parts passes a manual source it advances (docs/TESTING.md rule 2), so every timer of the role (the safety
/// pass, the activation relay's retention, the startup bounds, the coordinator's and custodian's deadlines, the stop
/// bound) runs on the one `time` given here.
///
/// | Environment value | Effect |
/// |-------------------|--------|
/// | `FABRIC_DATA_ROOT=<folder>` (required) | the data root and cache root of the run, so a suite never touches the owner's channel root |
/// | `FABRIC_KEYCHAIN_RUN=<id>` (required) | the Keychain namespace `app.fabric.test.<id>` (EI 4.2), whose items live in the run's keychain file in the data root (`RunKeychain`), so a suite never reaches the login keychain |
/// | `FABRIC_AGENT_LABEL=<label>` | with `FABRIC_DATA_ROOT`, the agent's own job is that launchd job (`AgentJobChoice`), which it removes when dormant, never the bundle's Login Items entry |
/// | `FABRIC_SUITE_SYSTEM_EVENTS=<prefix>` | the runner's stand-ins for sleep, wake and the network path, distributed notes under a prefix of the test namespace, come in beside the system's own (`SuiteSystemEvents`; rows E14 and G8) |
/// | `FABRIC_SUITE_SEARCH_ENGINE=blind-index\|search-file` | overrides the Advanced search preference for this launch, as in the app that registered the job |
/// | `FABRIC_DATA_JOB=footprint` | every account registers the fixture data migration `SuiteFootprintMigration` (DC's gate `AgentBundleGuiTests/agentRunsDataJobInChunksToItsEnd` and its report figure `AgentBundleGuiReportTests/dataJobFootprintReport`) |
///
/// None is role-like, so `LaunchRole.parse` never sees them as a role.
///
/// ```swift
/// let options = try AgentLaunchOptions.read(bundle: .main, environment: ProcessInfo.processInfo.environment, time: .system)
/// let paths = try options.paths()
/// ```
package struct AgentLaunchOptions: Sendable {
    /// The `Info.plist` key `bundle.sh --suite` writes.
    package static let suiteKey = "FabricTestSuite"

    /// The clocks every timer of the role runs on, and the activity their tasks are tracked in.
    package let time: TimeSource
    /// Where the data lives.
    package let root: AgentDataRoot
    /// Which Keychain items the agent uses.
    package let keychain: AgentKeychainChoice
    /// Which data migrations the accounts register.
    package let dataJob: AgentDataJob
    /// The agent's own background item.
    package let agentJob: AgentJobChoice
    /// Whether the runner's stand-ins for sleep, wake and the network path come in beside the system's.
    package let systemEvents: SuiteSystemEvents
    /// Which engine the Advanced preference or the suite override selected at launch.
    package let searchEngine: SearchEngineChoice

    /// The production options on `time`: the channel's root and namespace, this build's data migrations.
    package static func production(time: TimeSource, searchEngine: SearchEngineChoice = .shipped) -> AgentLaunchOptions {
        AgentLaunchOptions(time: time, root: .channel, keychain: .channel, dataJob: .released, searchEngine: searchEngine)
    }

    /// Options from their parts.
    package init(
        time: TimeSource, root: AgentDataRoot, keychain: AgentKeychainChoice, dataJob: AgentDataJob, agentJob: AgentJobChoice = .bundleItem,
        systemEvents: SuiteSystemEvents = .none, searchEngine: SearchEngineChoice = .shipped
    ) {
        self.searchEngine = searchEngine
        self.systemEvents = systemEvents
        self.time = time
        self.root = root
        self.keychain = keychain
        self.dataJob = dataJob
        self.agentJob = agentJob
    }

    /// The options of a process of `bundle` started with `environment`, on `time`: production unless the bundle was
    /// assembled for a test suite. A suite bundle without a data root and keychain run of its own is refused
    /// (`SuiteIsolation`), never put on the channel's folder or keychain items; `locations` are the channels' real
    /// folders its data root is compared with.
    package static func read(
        bundle: Bundle, environment: [String: String], time: TimeSource, locations: ChannelLocations = .user,
        searchPreference: SearchEngineChoice = .shipped
    ) throws(SuiteRefusal) -> AgentLaunchOptions {
        guard bundle.object(forInfoDictionaryKey: suiteKey) is String else {
            return .production(time: time, searchEngine: searchPreference)
        }
        let isolation = try SuiteIsolation.check(environment: environment, locations: locations)
        let root = AgentDataRoot.folder(isolation.root)
        let keychain = AgentKeychainChoice.testRun(isolation.keychainRun)
        let dataJob: AgentDataJob = environment["FABRIC_DATA_JOB"] == "footprint" ? .footprintFixture : .released
        let agentJob: AgentJobChoice =
            switch root {
            case .folder(let folder): .suite(environment: environment, root: folder)
            case .channel: .bundleItem
            }
        return AgentLaunchOptions(
            time: time, root: root, keychain: keychain, dataJob: dataJob, agentJob: agentJob,
            systemEvents: SuiteSystemEvents(environment[SuiteSystemEvents.variable]),
            searchEngine: SearchEngineChoice(suiteValue: environment[SearchEngineChoice.variable]) ?? searchPreference)
    }

    /// The data root's paths.
    package func paths() throws(FabricPathsError) -> FabricPaths {
        switch root {
        case .channel:
            return try FabricPaths.standard(for: BuildIdentity.channel)
        case .folder(let folder):
            return FabricPaths(root: folder, cachesRoot: folder.appending(path: "Caches", directoryHint: .isDirectory))
        }
    }

    /// The Keychain namespace.
    package var namespace: KeychainNamespace {
        switch keychain {
        case .channel: .channel(BuildIdentity.channel)
        case .testRun(let run): .testRun(run)
        }
    }

    /// The namespace of the process signals: the channel's, or one of the suite's own data root
    /// (`DistributedProcessSignals.namespace(root:)`), the same the app role on that root uses.
    package var signalNamespace: String {
        switch root {
        case .channel: DistributedProcessSignals.namespace(root: nil)
        case .folder(let folder): DistributedProcessSignals.namespace(root: folder)
        }
    }
}

/// Which data migrations the agent's accounts register (DC 2.6).
package enum AgentDataJob: Sendable, Equatable {
    /// The migrations this build releases (`DataMigrationSet.current`).
    case released
    /// The fixture migration `SuiteFootprintMigration` alone (test-suite bundles only).
    case footprintFixture
}

/// Where the agent's data lives.
package enum AgentDataRoot: Sendable, Equatable {
    /// The channel's root under the user's Library.
    case channel
    /// A test suite's folder.
    case folder(URL)
}

/// Which Keychain items the agent uses.
package enum AgentKeychainChoice: Sendable, Equatable {
    /// The channel's namespace.
    case channel
    /// One test run's namespace, `app.fabric.test.<id>`.
    case testRun(String)
}

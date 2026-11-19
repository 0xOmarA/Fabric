import FabricAgentRole
import FabricCore
import FabricPlatform
import FabricSearch
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// The real app's agent ignores every test setting one at a time, and each is live in a test copy, so no case can pass
/// on a setting nothing reads.
@Suite(.scratchDirectory)
struct ProductionAgentIgnoresSuiteSettingTests {
    /// The parts of the options a setting can move, compared as one value.
    struct Read: Equatable {
        /// Where the data lives.
        let root: AgentDataRoot
        /// Which keychain items.
        let keychain: AgentKeychainChoice
        /// Which data migrations.
        let dataJob: AgentDataJob
        /// The agent's own background item.
        let agentJob: AgentJobChoice
        /// The runner's stand-ins for sleep, wake and the network path.
        let systemEvents: SuiteSystemEvents
        /// The engine that answers message search.
        let searchEngine: SearchEngineChoice

        /// The parts of `options`.
        init(_ options: AgentLaunchOptions) {
            root = options.root
            keychain = options.keychain
            dataJob = options.dataJob
            agentJob = options.agentJob
            systemEvents = options.systemEvents
            searchEngine = options.searchEngine
        }
    }

    /// Every setting `AgentLaunchOptions` reads in a test copy, by name.
    static let settings: [String: [String: String]] = [
        "FABRIC_DATA_ROOT": ["FABRIC_DATA_ROOT": "/Volumes/Scratch/other/root"],
        "FABRIC_KEYCHAIN_RUN": ["FABRIC_KEYCHAIN_RUN": "other"],
        "FABRIC_DATA_JOB": ["FABRIC_DATA_JOB": "footprint"],
        "FABRIC_AGENT_LABEL": [AgentJobChoice.variable: "app.fabric.mac.acceptance.9.agent"],
        "FABRIC_SUITE_SYSTEM_EVENTS": [SuiteSystemEvents.variable: "app.fabric.test.acceptance-9.events"],
        "FABRIC_SUITE_SEARCH_ENGINE": ["FABRIC_SUITE_SEARCH_ENGINE": "blind-index"],
    ]

    /// A production bundle given the setting `name` alone reads the production options; a test copy given it reads
    /// others than the same copy without it.
    @Test(arguments: settings.keys.sorted())
    func productionAgentIgnoresTheSetting(_ name: String) throws {
        // Arrange
        let setting = try #require(Self.settings[name])
        let time = ManualTimeSource().timeSource
        let production = try AgentRolePartsTests.bundle(named: "IgnoringAgent", suite: .none)
        let suite = try AgentRolePartsTests.bundle(named: "ReadingAgent", suite: "gui")
        let own = ["FABRIC_DATA_ROOT": "/Volumes/Scratch/suite/root", "FABRIC_KEYCHAIN_RUN": "suite"]

        // Act
        let real = Read(try AgentLaunchOptions.read(bundle: production, environment: setting, time: time))
        let copyWith = Read(try AgentLaunchOptions.read(bundle: suite, environment: own.merging(setting) { _, setting in setting }, time: time))
        let copyWithout = Read(try AgentLaunchOptions.read(bundle: suite, environment: own, time: time))

        // Assert
        #expect(real == Read(.production(time: time)))
        #expect(copyWith != copyWithout)
    }

    /// The background role takes the same saved value as the window at launch. An explicit test override wins in a
    /// suite copy.
    @Test(arguments: SearchEngineChoice.allCases)
    func theAgentLaunchUsesTheAdvancedSearchPreference(_ choice: SearchEngineChoice) throws {
        // Arrange
        let time = ManualTimeSource().timeSource
        let production = try AgentRolePartsTests.bundle(named: "PreferredSearchAgent", suite: nil)
        let suite = try AgentRolePartsTests.bundle(named: "OverrideSearchAgent", suite: "gui")
        let other: SearchEngineChoice = choice == .searchFile ? .blindIndex : .searchFile
        let environment = [
            "FABRIC_DATA_ROOT": "/Volumes/Scratch/suite/root", "FABRIC_KEYCHAIN_RUN": "suite", SearchEngineChoice.variable: other.rawValue,
        ]

        // Act
        let normal = try AgentLaunchOptions.read(bundle: production, environment: environment, time: time, searchPreference: choice)
        let overridden = try AgentLaunchOptions.read(bundle: suite, environment: environment, time: time, searchPreference: choice)

        // Assert
        #expect(normal.searchEngine == choice)
        #expect(overridden.searchEngine == other)
    }
}

import FabricAppRole
import FabricCore
import FabricPlatform
import FabricUI
import Foundation
import Testing

/// The real app ignores every test setting one at a time: started with any single suite setting in its environment or
/// arguments (a stray `FABRIC_DATA_ROOT` in the terminal the owner launches it from), it reads exactly the production
/// options. Each case also shows the setting is live, since a test copy given the same setting reads something else, so
/// a case cannot pass on a setting nothing reads.
struct ProductionIgnoresSuiteSettingTests {
    /// One test setting: what it adds to the environment and arguments, and the arguments it is compared against in a
    /// test copy (a setting that only acts beside another, such as `--perf-owner-present` beside a scenario).
    struct Setting: Sendable, CustomTestStringConvertible {
        /// Its name.
        let name: String
        /// What it adds to the environment.
        let environment: [String: String]
        /// What it adds to the arguments.
        let arguments: [String]
        /// The arguments of both the copy with it and the copy without it.
        let base: [String]

        /// A setting from its parts.
        init(_ name: String, environment: [String: String] = [:], arguments: [String] = [], base: [String] = []) {
            self.name = name
            self.environment = environment
            self.arguments = arguments
            self.base = base
        }

        /// The name the test report shows.
        var testDescription: String { name }
    }

    /// The scenario arguments `--perf-owner-present` acts beside.
    static let scenario = ["--perf-scenario", "app.idleCPU", "--perf-root", "/Volumes/Scratch/suite/seeded"]

    /// Every setting `AppLaunchOptions` reads in a test copy.
    static let settings: [Setting] = [
        Setting("FABRIC_DATA_ROOT", environment: ["FABRIC_DATA_ROOT": "/Volumes/Scratch/other/root"]),
        Setting("FABRIC_KEYCHAIN_RUN", environment: ["FABRIC_KEYCHAIN_RUN": "other"]),
        Setting("FABRIC_APP_REPORT", environment: ["FABRIC_APP_REPORT": "/Volumes/Scratch/suite/report.jsonl"]),
        Setting("FABRIC_SIGN_IN_SERVER", environment: ["FABRIC_SIGN_IN_SERVER": "https://example.org"]),
        Setting("FABRIC_SUITE_CALL", environment: ["FABRIC_SUITE_CALL": "!room:example.org"]),
        Setting("FABRIC_SUITE_BROWSER", environment: ["FABRIC_SUITE_BROWSER": "loopback", "FABRIC_SUITE_BROWSER_ACCOUNT": "sub-ada"]),
        Setting("FABRIC_SUITE_CHOOSE", environment: [FileChoiceSource.variable: "/Volumes/Scratch/suite/choose"]),
        Setting("FABRIC_SUITE_FRAMES", environment: [SuiteFramesChoice.variable: SuiteFramesChoice.timerValue]),
        Setting("FABRIC_SUITE_DRIVER", environment: [SuiteDriverChoice.variable: "/Volumes/Scratch/suite/root/driver.sock"]),
        Setting("FABRIC_AGENT_LABEL", environment: [AgentJobChoice.variable: "app.fabric.mac.acceptance.9.agent"]),
        Setting("FABRIC_SUITE_SYSTEM_EVENTS", environment: [SuiteSystemEvents.variable: "app.fabric.test.acceptance-9.events"]),
        Setting("FABRIC_SUITE_SEARCH_ENGINE", environment: ["FABRIC_SUITE_SEARCH_ENGINE": "search-file"]),
        Setting("FABRIC_SUITE_HISTORY_FETCH", environment: ["FABRIC_SUITE_HISTORY_FETCH": "on"]),
        Setting("FABRIC_SUITE_WINDOW_CAP", environment: [AppLaunchOptions.windowCapVariable: "500"]),
        Setting("--no-agent-registration", arguments: [AppLaunchOptions.noAgentRegistration]),
        Setting("--self-test webrtc", arguments: ["--self-test", "webrtc"]),
        Setting("--self-test media", arguments: ["--self-test", "media"]),
        Setting("--perf-scenario", arguments: scenario),
        Setting("--perf-owner-present", arguments: [PerfAttendance.ownerPresentArgument], base: scenario),
    ]

    /// A production bundle given `setting` alone reads the production options; a test copy given it reads other options
    /// than the same copy without it.
    @Test(arguments: settings)
    func productionBundleIgnoresTheSetting(_ setting: Setting) throws {
        // Arrange
        let production = Bundle(for: ProductionMarker.self)
        let own = AppLaunchOptionsTests.isolated([:])
        let arguments = ["Fabric"] + setting.base + setting.arguments

        // Act
        let real = try AppLaunchOptions.read(bundle: production, arguments: arguments, environment: setting.environment, benchmarks: .included)
        let copyWith = try AppLaunchOptions.suite(
            arguments: arguments, environment: own.merging(setting.environment) { _, setting in setting }, benchmarks: .included)
        let copyWithout = try AppLaunchOptions.suite(arguments: ["Fabric"] + setting.base, environment: own, benchmarks: .included)

        // Assert
        #expect(real == .production)
        #expect(copyWith != copyWithout)
    }
}

/// A class of this test bundle, whose bundle has no `FabricTestSuite` key.
private final class ProductionMarker {}

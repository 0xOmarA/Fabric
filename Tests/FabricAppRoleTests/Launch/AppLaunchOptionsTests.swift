import FabricAppRole
import FabricCore
import Foundation
import Testing

/// The test-suite settings of the app role (backbone 1.4.1 "Test-suite arguments"): honoured only in a suite bundle,
/// and the benchmark scenario only in a build that compiled the benchmark arguments in.
struct AppLaunchOptionsTests {
    /// A production bundle (no `FabricTestSuite` key) ignores every suite setting, so a stray environment value or
    /// argument can never move a user's app onto another data root or skip agent registration.
    @Test func productionBundleIgnoresEverySuiteSetting() {
        // Arrange
        let environment = [
            "FABRIC_DATA_ROOT": "/Users/someone/elsewhere", "FABRIC_KEYCHAIN_RUN": "run", "FABRIC_APP_REPORT": "/Users/someone/report",
            "FABRIC_SIGN_IN_SERVER": "https://example.org", "FABRIC_SUITE_CALL": "!room:example.org",
        ]
        let arguments = ["/Applications/Fabric.app/Contents/MacOS/Fabric", "--no-agent-registration", "--self-test", "webrtc"]

        // Act
        let options = AppLaunchOptions.read(bundle: Bundle(for: BundleMarker.self), arguments: arguments, environment: environment, benchmarks: .included)

        // Assert
        #expect(options == .production)
    }

    /// A suite bundle reads the data root, the Keychain run, the report file, the registration switch, the self-test,
    /// the sign-in server of ES-S1 and the call room of ES-S5.
    @Test func suiteBundleReadsItsSettings() throws {
        // Arrange
        let environment = [
            "FABRIC_DATA_ROOT": "/Users/someone/root", "FABRIC_KEYCHAIN_RUN": "w121", "FABRIC_APP_REPORT": "/Users/someone/report.jsonl",
            "FABRIC_SIGN_IN_SERVER": "http://127.0.0.1:8448", "FABRIC_SUITE_CALL": "!call:127.0.0.1",
        ]
        let arguments = ["Fabric", "--no-agent-registration", "--self-test", "webrtc"]

        // Act
        let options = AppLaunchOptions.suite(arguments: arguments, environment: environment, benchmarks: .excluded)

        // Assert
        #expect(options.root == .folder(URL(filePath: "/Users/someone/root", directoryHint: .isDirectory)))
        #expect(options.keychain == .testRun("w121"))
        #expect(options.report == .file(URL(filePath: "/Users/someone/report.jsonl", directoryHint: .notDirectory)))
        #expect(options.registration == .skipped)
        #expect(options.selfTest == .webrtc)
        #expect(options.scenario == .none)
        #expect(options.signIn == .oauth(server: "http://127.0.0.1:8448"))
        #expect(options.call == .voice(room: try RoomId("!call:127.0.0.1")))
    }

    /// A suite bundle reads `--self-test media` (CR-W12-88) as the media self-test, and a production bundle ignores it.
    @Test func suiteBundleReadsTheMediaSelfTestAndProductionIgnoresIt() {
        // Arrange
        let arguments = ["Fabric", "--self-test", "media"]

        // Act
        let suite = AppLaunchOptions.suite(arguments: arguments, environment: [:], benchmarks: .excluded)
        let production = AppLaunchOptions.read(bundle: Bundle(for: BundleMarker.self), arguments: arguments, environment: [:], benchmarks: .excluded)

        // Assert
        #expect(suite.selfTest == .media)
        #expect(production.selfTest == .none)
    }

    /// The benchmark scenario needs both arguments and a bench build; its seeded root becomes the data root.
    @Test(arguments: [BenchmarkSupport.included, .excluded])
    func perfScenarioNeedsABenchBuildAndUsesItsSeededRoot(benchmarks: BenchmarkSupport) {
        // Arrange
        let arguments = ["Fabric", "--perf-scenario", "app.coldLaunch", "--perf-root", "/Users/someone/seeded"]
        let environment = ["FABRIC_DATA_ROOT": "/Users/someone/root"]

        // Act
        let options = AppLaunchOptions.suite(arguments: arguments, environment: environment, benchmarks: benchmarks)

        // Assert
        switch benchmarks {
        case .included:
            #expect(options.scenario == .scenario(name: "app.coldLaunch", root: URL(filePath: "/Users/someone/seeded", directoryHint: .isDirectory)))
            #expect(options.root == .folder(URL(filePath: "/Users/someone/seeded", directoryHint: .isDirectory)))
        case .excluded:
            #expect(options.scenario == .none)
            #expect(options.root == .folder(URL(filePath: "/Users/someone/root", directoryHint: .isDirectory)))
        }
    }

    /// A relative data root, an empty Keychain run, a repeated option, an unknown self-test and a call room that is not a
    /// room ID are each refused, leaving the channel's value (or none) in place.
    @Test func malformedSuiteSettingsFallBackToTheChannel() {
        // Arrange
        let environment = [
            "FABRIC_DATA_ROOT": "relative/root", "FABRIC_KEYCHAIN_RUN": "", "FABRIC_APP_REPORT": "report.jsonl", "FABRIC_SUITE_CALL": "not a room",
        ]
        let arguments = ["Fabric", "--self-test", "webrtc", "--self-test", "webrtc", "--perf-scenario", "app.coldLaunch"]

        // Act
        let options = AppLaunchOptions.suite(arguments: arguments, environment: environment, benchmarks: .included)

        // Assert
        #expect(options.root == .channel)
        #expect(options.keychain == .channel)
        #expect(options.report == .none)
        #expect(options.selfTest == .none)
        #expect(options.scenario == .none)
        #expect(options.registration == .reconcile)
        #expect(options.call == .none)
    }
}

/// A class of this test bundle, whose bundle has no `FabricTestSuite` key.
private final class BundleMarker {}

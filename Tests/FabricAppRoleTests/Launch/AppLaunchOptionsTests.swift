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
            "FABRIC_SIGN_IN_SERVER": "https://example.org",
        ]
        let arguments = ["/Applications/Fabric.app/Contents/MacOS/Fabric", "--no-agent-registration", "--self-test", "webrtc"]

        // Act
        let options = AppLaunchOptions.read(bundle: Bundle(for: BundleMarker.self), arguments: arguments, environment: environment, benchmarks: .included)

        // Assert
        #expect(options == .production)
    }

    /// A suite bundle reads the data root, the Keychain run, the report file, the registration switch, the self-test and
    /// the sign-in server of ES-S1.
    @Test func suiteBundleReadsItsSettings() {
        // Arrange
        let environment = [
            "FABRIC_DATA_ROOT": "/Users/someone/root", "FABRIC_KEYCHAIN_RUN": "w121", "FABRIC_APP_REPORT": "/Users/someone/report.jsonl",
            "FABRIC_SIGN_IN_SERVER": "http://127.0.0.1:8448",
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

    /// A relative data root, an empty Keychain run, a repeated option and an unknown self-test are each refused, leaving
    /// the channel's value in place.
    @Test func malformedSuiteSettingsFallBackToTheChannel() {
        // Arrange
        let environment = ["FABRIC_DATA_ROOT": "relative/root", "FABRIC_KEYCHAIN_RUN": "", "FABRIC_APP_REPORT": "report.jsonl"]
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
    }
}

/// A class of this test bundle, whose bundle has no `FabricTestSuite` key.
private final class BundleMarker {}

import FabricAppRole
import FabricCallMedia
import FabricCore
import FabricPlatform
import FabricTestTime
import Foundation
import Testing

/// The test-suite settings of the app role (backbone 1.4.1 "Test-suite arguments"): honoured only in a suite bundle,
/// and the benchmark scenario only in a build that compiled the benchmark arguments in.
struct AppLaunchOptionsTests {
    /// A production bundle (no `FabricTestSuite` key) ignores every suite setting, so a stray environment value or
    /// argument can never move a user's app onto another data root, skip agent registration or replace the system browser
    /// session of sign-in with the loopback browser.
    @Test func productionBundleIgnoresEverySuiteSetting() {
        // Arrange
        let environment = [
            "FABRIC_DATA_ROOT": "/Users/someone/elsewhere", "FABRIC_KEYCHAIN_RUN": "run", "FABRIC_APP_REPORT": "/Users/someone/report",
            "FABRIC_SIGN_IN_SERVER": "https://example.org", "FABRIC_SUITE_CALL": "!room:example.org", "FABRIC_WINDOW_SCREEN": "builtin",
            "FABRIC_SUITE_BROWSER": "loopback", "FABRIC_SUITE_BROWSER_ACCOUNT": "sub-ada",
            "FABRIC_SUITE_FRAMES": "timer",
        ]
        let arguments = ["/Applications/Fabric.app/Contents/MacOS/Fabric", "--no-agent-registration", "--self-test", "webrtc"]

        // Act
        let options = AppLaunchOptions.read(bundle: Bundle(for: BundleMarker.self), arguments: arguments, environment: environment, benchmarks: .included)

        // Assert
        #expect(options == .production)
        #expect(options.browser == .system)
    }

    /// A suite bundle reads the data root, the Keychain run, the report file, the registration switch, the self-test,
    /// the sign-in server of ES-S1 and the call room of ES-S5.
    @Test func suiteBundleReadsItsSettings() throws {
        // Arrange
        let environment = [
            "FABRIC_DATA_ROOT": "/Users/someone/root", "FABRIC_KEYCHAIN_RUN": "w121", "FABRIC_APP_REPORT": "/Users/someone/report.jsonl",
            "FABRIC_SIGN_IN_SERVER": "http://127.0.0.1:8448", "FABRIC_SUITE_CALL": "!call:127.0.0.1",
            "FABRIC_SUITE_BROWSER": "loopback", "FABRIC_SUITE_BROWSER_ACCOUNT": "sub-ada",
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
        #expect(options.browser == .loopback(account: "sub-ada"))
        #expect(AppLaunchOptions.suite(arguments: arguments, environment: [:], benchmarks: .excluded).browser == .system)
    }

    /// A suite bundle on its own data root runs its agent as the launchd job `FABRIC_AGENT_LABEL` names, and its signals
    /// carry that root's namespace; on the channel's root it keeps the bundle's item and the channel's namespace; a
    /// production bundle ignores the label.
    @Test func suiteBundleOnItsOwnRootNamesItsAgentJobAndSignalNamespace() {
        // Arrange
        let environment = ["FABRIC_DATA_ROOT": "/Volumes/Scratch/acceptance/2/root", AgentJobChoice.variable: "app.fabric.mac.dev.acceptance.2"]
        let root = URL(filePath: "/Volumes/Scratch/acceptance/2/root", directoryHint: .isDirectory)

        // Act
        let suite = AppLaunchOptions.suite(arguments: ["Fabric"], environment: environment, benchmarks: .excluded)
        let channelRoot = AppLaunchOptions.suite(arguments: ["Fabric"], environment: [AgentJobChoice.variable: "app.fabric.x"], benchmarks: .excluded)
        let production = AppLaunchOptions.read(bundle: Bundle(for: BundleMarker.self), arguments: ["Fabric"], environment: environment, benchmarks: .excluded)

        // Assert
        #expect(suite.agentJob == .launchdJob(label: "app.fabric.mac.dev.acceptance.2", root: root))
        #expect(suite.registration == .reconcile)
        #expect(suite.signalNamespace == DistributedProcessSignals.namespace(root: root))
        #expect(suite.signalNamespace != BuildIdentity.bundleIdentifier)
        #expect(channelRoot.agentJob == .bundleItem)
        #expect(channelRoot.signalNamespace == BuildIdentity.bundleIdentifier)
        #expect(production.agentJob == .bundleItem)
        #expect(production.signalNamespace == BuildIdentity.bundleIdentifier)
    }

    /// A suite bundle, which a test runs, plays and captures through silent stand-ins whatever its settings: its calls
    /// run on the suite bundle's media configuration, which opens no device, and its alert sounds are recorded, never
    /// played. The shipping app keeps the Mac's devices, and the suite key the call engine's gate refuses is the one the
    /// options read.
    @Test @MainActor func suiteBundleUsesSilentDevicesAndTheShippingAppTheMacs() {
        // Arrange
        let suite = AppLaunchOptions.suite(arguments: ["Fabric"], environment: [:], benchmarks: .excluded)
        let production = AppLaunchOptions.read(bundle: Bundle(for: BundleMarker.self), arguments: ["Fabric"], environment: [:], benchmarks: .excluded)

        // Act
        let suiteMedia = suite.devices.callMedia
        let suiteSounds = suite.devices.alertSounds()
        let shippingMedia = production.devices.callMedia

        // Assert
        #expect(suite.devices == .silent)
        #expect(suiteMedia == .suiteBundle)
        #expect(suiteMedia.audio == .silent)
        #expect(suiteSounds is SilentAlertSounds)
        #expect(production.devices == AppLaunchOptions.production.devices)
        #expect(shippingMedia.captureAccess == .requestWhenNeeded)
        #expect(shippingMedia.audio != .silent)
        #expect(SystemDeviceGate.suiteKey == AppLaunchOptions.suiteKey)
    }

    /// The window's frames come from its display link in a production bundle whatever `FABRIC_SUITE_FRAMES` says, so a
    /// stray environment value can never take the shipping app off the display path; a suite bundle takes a timer only
    /// for exactly `timer`.
    @Test func onlyASuiteBundleTakesTheTimerFrameSource() {
        // Arrange
        let timer = [SuiteFramesChoice.variable: "timer"]

        // Act
        let production = AppLaunchOptions.read(bundle: Bundle(for: BundleMarker.self), arguments: ["Fabric"], environment: timer, benchmarks: .included)
        let suite = AppLaunchOptions.suite(arguments: ["Fabric"], environment: timer, benchmarks: .excluded)
        let unset = AppLaunchOptions.suite(arguments: ["Fabric"], environment: [:], benchmarks: .excluded)
        let other = AppLaunchOptions.suite(arguments: ["Fabric"], environment: [SuiteFramesChoice.variable: "Timer "], benchmarks: .excluded)

        // Assert
        #expect(production.frames == .display)
        #expect(AppLaunchOptions.production.frames == .display)
        #expect(suite.frames == .timer)
        #expect(unset.frames == .display)
        #expect(other.frames == .display)
    }

    /// The display choice makes the window's display link and the timer choice a timer, so what the options read is
    /// what the window gets.
    @Test @MainActor func eachFramesChoiceMakesItsSource() {
        // Arrange
        let time = ManualTimeSource().timeSource

        // Act
        let display = SuiteFramesChoice.display.sources(time: time)
        let timer = SuiteFramesChoice.timer.sources(time: time)

        // Assert
        #expect(display is DisplayLinkFrames)
        #expect(timer is TimerFrames)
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

    /// A suite bundle reads `--self-test delivered-notifications` and `--self-test remove-notifications` as the
    /// notification self-tests the acceptance runner reads and empties Notification Center with, and a production bundle
    /// ignores both.
    @Test func suiteBundleReadsTheNotificationSelfTestsAndProductionIgnoresThem() {
        // Arrange
        let names = ["delivered-notifications", "remove-notifications"]

        // Act
        let suite = names.map { AppLaunchOptions.suite(arguments: ["Fabric", "--self-test", $0], environment: [:], benchmarks: .excluded).selfTest }
        let production = names.map {
            AppLaunchOptions.read(bundle: Bundle(for: BundleMarker.self), arguments: ["Fabric", "--self-test", $0], environment: [:], benchmarks: .excluded)
                .selfTest
        }

        // Assert
        #expect(suite == [.deliveredNotifications, .removeNotifications])
        #expect(production == [.none, .none])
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

    /// ES-B11: the owner is at the Mac only when a bench scenario's launch says so with `--perf-owner-present`; without
    /// it, without a scenario, or in a production bundle, nobody is (`app.idleCPU` then refuses to take the focus).
    @Test func ownerIsAtTheMacOnlyWhenABenchScenarioSaysSo() {
        // Arrange
        let scenario = ["Fabric", "--perf-scenario", "app.idleCPU", "--perf-root", "/Users/someone/seeded"]

        // Act
        let present = AppLaunchOptions.suite(arguments: scenario + ["--perf-owner-present"], environment: [:], benchmarks: .included)
        let unsaid = AppLaunchOptions.suite(arguments: scenario, environment: [:], benchmarks: .included)
        let noScenario = AppLaunchOptions.suite(arguments: ["Fabric", "--perf-owner-present"], environment: [:], benchmarks: .included)
        let noBench = AppLaunchOptions.suite(arguments: scenario + ["--perf-owner-present"], environment: [:], benchmarks: .excluded)
        let production = AppLaunchOptions.read(
            bundle: Bundle(for: BundleMarker.self), arguments: scenario + ["--perf-owner-present"], environment: [:], benchmarks: .included)

        // Assert
        #expect(present.attendance == .ownerPresent)
        #expect(unsaid.attendance == .unattended)
        #expect(noScenario.attendance == .unattended)
        #expect(noBench.attendance == .unattended)
        #expect(production.attendance == .unattended)
    }

    /// The acceptance driver's in-app socket (`FABRIC_SUITE_DRIVER`) can press any control, so a production bundle
    /// ignores the setting even when it names a path inside the data root the same environment gives; a suite bundle
    /// on that data root reads it.
    @Test func productionBundleNeverOpensTheDriverSocket() {
        // Arrange
        let environment = ["FABRIC_DATA_ROOT": "/Volumes/Scratch/acceptance/3/A2/root", SuiteDriverChoice.variable: "/Volumes/Scratch/acceptance/3/A2/root/driver/socket"]

        // Act
        let production = AppLaunchOptions.read(bundle: Bundle(for: BundleMarker.self), arguments: ["Fabric"], environment: environment, benchmarks: .excluded)
        let suite = AppLaunchOptions.suite(arguments: ["Fabric"], environment: environment, benchmarks: .excluded)

        // Assert
        #expect(production.driver == .none)
        #expect(production == .production)
        #expect(
            suite.driver
                == .socket(
                    URL(filePath: "/Volumes/Scratch/acceptance/3/A2/root/driver/socket", directoryHint: .notDirectory),
                    root: URL(filePath: "/Volumes/Scratch/acceptance/3/A2/root", directoryHint: .isDirectory)))
    }

    /// A suite bundle takes the driver's socket only strictly inside a data root of its own: not on the channel's
    /// root, not outside its root, not the root itself, not a relative path, not one with `.` or `..` parts and not
    /// one inside an account directory.
    @Test func suiteBundleTakesTheDriverSocketOnlyInsideItsDataRoot() {
        // Arrange
        let root = "/Volumes/Scratch/acceptance/3/A2/root"
        let refused = [
            [SuiteDriverChoice.variable: root + "/driver/socket"],
            ["FABRIC_DATA_ROOT": root, SuiteDriverChoice.variable: "/Volumes/Scratch/acceptance/3/A2/other/socket"],
            ["FABRIC_DATA_ROOT": root, SuiteDriverChoice.variable: root],
            ["FABRIC_DATA_ROOT": root, SuiteDriverChoice.variable: root + "/"],
            ["FABRIC_DATA_ROOT": root, SuiteDriverChoice.variable: "driver/socket"],
            ["FABRIC_DATA_ROOT": root, SuiteDriverChoice.variable: root + "/../other/socket"],
            ["FABRIC_DATA_ROOT": root, SuiteDriverChoice.variable: root + "/./socket"],
            ["FABRIC_DATA_ROOT": root, SuiteDriverChoice.variable: root + "//socket"],
            ["FABRIC_DATA_ROOT": root + "2", SuiteDriverChoice.variable: root + "/socket"],
            ["FABRIC_DATA_ROOT": root, SuiteDriverChoice.variable: root + "/accounts/AK1/socket"],
        ]

        // Act
        let choices = refused.map { AppLaunchOptions.suite(arguments: ["Fabric"], environment: $0, benchmarks: .excluded).driver }

        // Assert
        #expect(choices == Array(repeating: SuiteDriverChoice.none, count: refused.count))
    }

    /// The attention stand-in (`FABRIC_SUITE_ATTENTION`) replaces what the app knows of the person at the Mac, which
    /// decides when read receipts go out, so a production bundle ignores it even on a data root the same environment
    /// gives; a suite bundle takes `attended` or `idle` only on a data root of its own, and nothing else.
    @Test func onlyASuiteBundleOnItsOwnRootTakesTheAttentionStandIn() {
        // Arrange
        let root = "/Volumes/Scratch/acceptance/3/B8/root"
        let attended = ["FABRIC_DATA_ROOT": root, SuiteAttendance.variable: "attended"]
        let refused = [
            [SuiteAttendance.variable: "attended"], ["FABRIC_DATA_ROOT": "relative/root", SuiteAttendance.variable: "attended"],
            ["FABRIC_DATA_ROOT": root, SuiteAttendance.variable: "Attended"], ["FABRIC_DATA_ROOT": root, SuiteAttendance.variable: ""],
            ["FABRIC_DATA_ROOT": root],
        ]

        // Act
        let production = AppLaunchOptions.read(bundle: Bundle(for: BundleMarker.self), arguments: ["Fabric"], environment: attended, benchmarks: .excluded)
        let suite = AppLaunchOptions.suite(arguments: ["Fabric"], environment: attended, benchmarks: .excluded)
        let idle = AppLaunchOptions.suite(
            arguments: ["Fabric"], environment: ["FABRIC_DATA_ROOT": root, SuiteAttendance.variable: "idle"], benchmarks: .excluded)
        let choices = refused.map { AppLaunchOptions.suite(arguments: ["Fabric"], environment: $0, benchmarks: .excluded).attention }

        // Assert
        #expect(production.attention == .observed)
        #expect(production == .production)
        #expect(suite.attention == .standIn(.attended))
        #expect(idle.attention == .standIn(.idle))
        #expect(choices == Array(repeating: SuiteAttentionChoice.observed, count: refused.count))
    }

    /// The process's reading of each choice: as observed, or a stand-in at the chosen value.
    @Test func eachAttentionChoiceMakesItsReading() {
        // Arrange
        let choices = [SuiteAttentionChoice.observed, .standIn(.idle)]

        // Act
        let observed = choices[0].reading()
        let idle = choices[1].reading()

        // Assert
        #expect({ if case .observed = observed { true } else { false } }())
        #expect({ if case .standIn(let standIn) = idle { standIn.attendance == .idle } else { false } }())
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

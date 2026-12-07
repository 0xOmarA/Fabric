import FabricAppRole
import FabricCallMedia
import FabricCore
import FabricPlatform
import FabricRuntime
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// The test-suite settings of the app role (backbone 1.4.1 "Test-suite arguments"): honoured only in a suite bundle,
/// and the benchmark scenario only in a build that compiled the benchmark arguments in.
struct AppLaunchOptionsTests {
    /// `environment` with a data root and keychain run of the test's own where it names none, as every test copy is
    /// started (`SuiteIsolation`); the paths are never created.
    static func isolated(_ environment: [String: String]) -> [String: String] {
        environment.merging(["FABRIC_DATA_ROOT": "/Volumes/Scratch/suite/root", "FABRIC_KEYCHAIN_RUN": "suite"]) { own, _ in own }
    }

    /// A production bundle (no `FabricTestSuite` key) ignores every suite setting, so a stray environment value or
    /// argument can never move a user's app onto another data root, skip agent registration, replace the system browser
    /// session of sign-in with the loopback browser, or turn the history sync off (on in every production build since
    /// the owner's order of 2026-11-22).
    @Test func productionBundleIgnoresEverySuiteSetting() throws {
        // Arrange
        let environment = [
            "FABRIC_DATA_ROOT": "/Users/someone/elsewhere", "FABRIC_KEYCHAIN_RUN": "run", "FABRIC_APP_REPORT": "/Users/someone/report",
            "FABRIC_SIGN_IN_SERVER": "https://example.org", "FABRIC_SUITE_CALL": "!room:example.org", "FABRIC_WINDOW_SCREEN": "builtin",
            "FABRIC_SUITE_BROWSER": "loopback", "FABRIC_SUITE_BROWSER_ACCOUNT": "sub-ada",
            "FABRIC_SUITE_FRAMES": "timer", "FABRIC_SUITE_HISTORY_FETCH": "off",
        ]
        let arguments = ["/Applications/Fabric.app/Contents/MacOS/Fabric", "--no-agent-registration", "--self-test", "webrtc"]

        // Act
        let options = try AppLaunchOptions.read(bundle: Bundle(for: BundleMarker.self), arguments: arguments, environment: environment, benchmarks: .included)

        // Assert
        #expect(options == .production)
        #expect(options.browser == .system)
        #expect(options.historyFetch == .on)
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
        let options = try AppLaunchOptions.suite(arguments: arguments, environment: environment, benchmarks: .excluded)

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
        #expect(try AppLaunchOptions.suite(arguments: arguments, environment: Self.isolated([:]), benchmarks: .excluded).browser == .system)
        #expect(options.historyFetch == .off)
    }

    /// A suite bundle on its own data root runs its agent as the launchd job `FABRIC_AGENT_LABEL` names, and its signals
    /// carry that root's namespace; without a root of its own it is refused rather than put on the channel's; a
    /// production bundle ignores the label.
    @Test func suiteBundleOnItsOwnRootNamesItsAgentJobAndSignalNamespace() throws {
        // Arrange
        let environment = ["FABRIC_DATA_ROOT": "/Volumes/Scratch/acceptance/2/root", AgentJobChoice.variable: "app.fabric.acceptance.2.agent"]
        let root = URL(filePath: "/Volumes/Scratch/acceptance/2/root", directoryHint: .isDirectory)

        // Act
        let suite = try AppLaunchOptions.suite(arguments: ["Fabric"], environment: Self.isolated(environment), benchmarks: .excluded)
        let noRoot = Result { () throws(SuiteRefusal) in
            try AppLaunchOptions.suite(arguments: ["Fabric"], environment: [AgentJobChoice.variable: "app.fabric.x", "FABRIC_KEYCHAIN_RUN": "suite"], benchmarks: .excluded)
        }
        let production = try AppLaunchOptions.read(bundle: Bundle(for: BundleMarker.self), arguments: ["Fabric"], environment: environment, benchmarks: .excluded)

        // Assert
        #expect(suite.agentJob == .launchdJob(label: "app.fabric.acceptance.2.agent", root: root))
        #expect(suite.registration == .reconcile)
        #expect(suite.signalNamespace == DistributedProcessSignals.namespace(root: root))
        #expect(suite.signalNamespace != BuildIdentity.bundleIdentifier)
        #expect(throws: SuiteRefusal.noDataRoot) { try noRoot.get() }
        #expect(production.agentJob == .bundleItem)
        #expect(production.signalNamespace == BuildIdentity.bundleIdentifier)
    }

    /// A production bundle never asks the acceptance runner to run its agent's `launchctl` commands: whatever the
    /// environment names, it registers its agent the way it ships, through Service Management. A suite bundle on its
    /// own data root that names its instance's socket hands its job's commands to the runner.
    @Test func onlyASuiteBundleOnItsOwnRootAsksTheRunnerAndProductionRegistersAsItShips() throws {
        // Arrange
        let environment = [
            "FABRIC_DATA_ROOT": "/Volumes/Scratch/acceptance/90/B2/root", AgentJobChoice.variable: "app.fabric.acceptance.90.agent",
            LaunchctlExecutor.variable: "/Volumes/Scratch/acceptance/90/launchd/socket",
        ]

        // Act
        let production = try AppLaunchOptions.read(bundle: Bundle(for: BundleMarker.self), arguments: ["Fabric"], environment: environment, benchmarks: .excluded)
        let suite = try AppLaunchOptions.suite(arguments: ["Fabric"], environment: Self.isolated(environment), benchmarks: .excluded)
        let shipping = production.agentJob.registration(bundle: .main, environment: environment)
        let test = suite.agentJob.registration(bundle: .main, environment: environment) as? LaunchdJobRegistration

        // Assert
        #expect(production == .production)
        #expect(shipping is ServiceManagementRegistration)
        #expect(test?.executor == .runner(socket: URL(filePath: "/Volumes/Scratch/acceptance/90/launchd/socket", directoryHint: .notDirectory)))
    }

    /// A suite bundle, which a test runs, plays and captures through silent stand-ins whatever its settings: its calls
    /// run on the suite bundle's media configuration, which opens no device, and its alert sounds are recorded, never
    /// played. The shipping app keeps the Mac's devices, and the suite key the call engine's gate refuses is the one the
    /// options read.
    @Test @MainActor func suiteBundleUsesSilentDevicesAndTheShippingAppTheMacs() throws {
        // Arrange
        let suite = try AppLaunchOptions.suite(arguments: ["Fabric"], environment: Self.isolated([:]), benchmarks: .excluded)
        let production = try AppLaunchOptions.read(bundle: Bundle(for: BundleMarker.self), arguments: ["Fabric"], environment: [:], benchmarks: .excluded)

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

    /// A suite bundle's call windows and ring panels go on screen among its own windows, as its main window, never in
    /// front of another application's (a test's call must not land over the work of the person at the Mac); the shipping
    /// app brings them to the front of every application, as a ringing call should. Through the composition's parts too.
    @Test @MainActor func suiteBundleKeepsCallSurfacesAmongItsWindowsAndTheShippingAppBringsThemToTheFront() throws {
        // Arrange
        let suite = try AppLaunchOptions.suite(arguments: ["Fabric"], environment: Self.isolated([:]), benchmarks: .excluded)
        let production = try AppLaunchOptions.read(bundle: Bundle(for: BundleMarker.self), arguments: ["Fabric"], environment: [:], benchmarks: .excluded)

        // Act
        let suiteSurfaces = suite.devices.callSurfaces
        let shippingSurfaces = production.devices.callSurfaces

        // Assert
        #expect(suiteSurfaces == .amongOwnWindows)
        #expect(shippingSurfaces == .onScreen)
    }

    /// The window's frames come from its display link in a production bundle whatever `FABRIC_SUITE_FRAMES` says, so a
    /// stray environment value can never take the shipping app off the display path; a suite bundle takes a timer only
    /// for exactly `timer`.
    @Test func onlyASuiteBundleTakesTheTimerFrameSource() throws {
        // Arrange
        let timer = [SuiteFramesChoice.variable: "timer"]

        // Act
        let production = try AppLaunchOptions.read(bundle: Bundle(for: BundleMarker.self), arguments: ["Fabric"], environment: timer, benchmarks: .included)
        let suite = try AppLaunchOptions.suite(arguments: ["Fabric"], environment: Self.isolated(timer), benchmarks: .excluded)
        let unset = try AppLaunchOptions.suite(arguments: ["Fabric"], environment: Self.isolated([:]), benchmarks: .excluded)
        let other = try AppLaunchOptions.suite(arguments: ["Fabric"], environment: Self.isolated([SuiteFramesChoice.variable: "Timer "]), benchmarks: .excluded)

        // Assert
        #expect(production.frames == .display)
        #expect(AppLaunchOptions.production.frames == .display)
        #expect(suite.frames == .timer)
        #expect(unset.frames == .display)
        #expect(other.frames == .display)
    }

    /// A conversation's window cap is the shipped one in a production bundle whatever `FABRIC_SUITE_WINDOW_CAP` says; a
    /// suite bundle takes a positive whole number and keeps the shipped cap for anything else.
    @Test func onlyASuiteBundleTakesASmallerWindowCap() throws {
        // Arrange
        let cap = [AppLaunchOptions.windowCapVariable: "500"]

        // Act
        let production = try AppLaunchOptions.read(bundle: Bundle(for: BundleMarker.self), arguments: ["Fabric"], environment: cap, benchmarks: .included)
        let suite = try AppLaunchOptions.suite(arguments: ["Fabric"], environment: Self.isolated(cap), benchmarks: .excluded)
        let others = try ["0", "-5", "500 ", "many"].map { value in
            try AppLaunchOptions.suite(arguments: ["Fabric"], environment: Self.isolated([AppLaunchOptions.windowCapVariable: value]), benchmarks: .excluded)
        }

        // Assert
        #expect(production.windowCap == nil)
        #expect(AppLaunchOptions.production.windowCap == nil)
        #expect(suite.windowCap == 500)
        #expect(others.allSatisfy { $0.windowCap == nil })
    }

    /// The main window's first size is the default in a production bundle whatever `FABRIC_SUITE_WINDOW_SIZE` says; a
    /// suite bundle takes `<width>x<height>` in positive whole points and keeps the default for anything else.
    @Test func onlyASuiteBundleOpensItsWindowAtAGivenSize() throws {
        // Arrange
        let size = [AppLaunchOptions.windowSizeVariable: "1399x978"]

        // Act
        let production = try AppLaunchOptions.read(bundle: Bundle(for: BundleMarker.self), arguments: ["Fabric"], environment: size, benchmarks: .included)
        let suite = try AppLaunchOptions.suite(arguments: ["Fabric"], environment: Self.isolated(size), benchmarks: .excluded)
        let others = try ["0x978", "1399", "1399x978x1", "wide"].map { value in
            try AppLaunchOptions.suite(arguments: ["Fabric"], environment: Self.isolated([AppLaunchOptions.windowSizeVariable: value]), benchmarks: .excluded)
        }

        // Assert
        #expect(production.windowSize == nil)
        #expect(suite.windowSize == CGSize(width: 1399, height: 978))
        #expect(others.allSatisfy { $0.windowSize == nil })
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

    /// A production bundle reads its position from Core Location whatever `FABRIC_SUITE_LOCATION` says; a suite bundle
    /// never does: it reads the fixed position, refusal or failure the variable names, and without it location is
    /// restricted, so no suite copy ever raises the system's location prompt. Only a fixed choice is asked for a fix
    /// here, so this test process never asks Core Location even when the reading is wrong.
    @Test func onlyASuiteBundleReadsAFixedPositionAndNeverCoreLocation() async throws {
        // Arrange
        let position = [SuiteLocationChoice.variable: "51.5007,-0.1246,20"]
        let read: (String?) throws -> SuiteLocationChoice = { value in
            let root = ["FABRIC_DATA_ROOT": "/Users/someone/root", "FABRIC_KEYCHAIN_RUN": "location"]
            let environment = value.map { root.merging([SuiteLocationChoice.variable: $0]) { $1 } } ?? root
            return try AppLaunchOptions.suite(arguments: ["Fabric"], environment: environment, benchmarks: .excluded).location
        }

        // Act
        let production = try AppLaunchOptions.read(bundle: Bundle(for: BundleMarker.self), arguments: ["Fabric"], environment: position, benchmarks: .included)
        let fixed = try read("51.5007,-0.1246,20")
        let defaultAccuracy = try read("51.5007,-0.1246")
        guard case .fixed = fixed else {
            Issue.record("a suite bundle with FABRIC_SUITE_LOCATION reads \(fixed), not a fixed position")
            return
        }
        let fix = await fixed.source(time: ManualTimeSource().timeSource).oneFix()

        // Assert
        #expect(production.location == .system)
        #expect(AppLaunchOptions.production.location == .system)
        #expect(fixed == .fixed(.fix(LocationFix(latitude: 51.5007, longitude: -0.1246, altitude: .unknown, accuracy: 20))))
        #expect(defaultAccuracy == .fixed(.fix(LocationFix(latitude: 51.5007, longitude: -0.1246, altitude: .unknown, accuracy: 35))))
        #expect(fix == .fix(LocationFix(latitude: 51.5007, longitude: -0.1246, altitude: .unknown, accuracy: 20)))
        #expect(try read("denied") == .fixed(.refused(.denied)))
        #expect(try read("unavailable") == .fixed(.failed(.unavailable)))
        #expect(try read(nil) == .fixed(.refused(.restricted)))
        for malformed in ["91,0", "0,181", "51.5", "51.5,-0.12,0", "here"] {
            #expect(try read(malformed) == .fixed(.refused(.restricted)), "\(malformed)")
        }
    }

    /// A suite bundle reads `--self-test media` (CR-W12-88) as the media self-test, and a production bundle ignores it.
    @Test func suiteBundleReadsTheMediaSelfTestAndProductionIgnoresIt() throws {
        // Arrange
        let arguments = ["Fabric", "--self-test", "media"]

        // Act
        let suite = try AppLaunchOptions.suite(arguments: arguments, environment: Self.isolated([:]), benchmarks: .excluded)
        let production = try AppLaunchOptions.read(bundle: Bundle(for: BundleMarker.self), arguments: arguments, environment: [:], benchmarks: .excluded)

        // Assert
        #expect(suite.selfTest == .media)
        #expect(production.selfTest == .none)
    }

    /// A suite bundle reads `--self-test delivered-notifications` and `--self-test remove-notifications` as the
    /// notification self-tests the acceptance runner reads and empties Notification Center with, and a production bundle
    /// ignores both.
    @Test func suiteBundleReadsTheNotificationSelfTestsAndProductionIgnoresThem() throws {
        // Arrange
        let names = ["delivered-notifications", "remove-notifications"]

        // Act
        let suite = try names.map {
            try AppLaunchOptions.suite(arguments: ["Fabric", "--self-test", $0], environment: Self.isolated([:]), benchmarks: .excluded).selfTest
        }
        let production = try names.map {
            try AppLaunchOptions.read(bundle: Bundle(for: BundleMarker.self), arguments: ["Fabric", "--self-test", $0], environment: [:], benchmarks: .excluded)
                .selfTest
        }

        // Assert
        #expect(suite == [.deliveredNotifications, .removeNotifications])
        #expect(production == [.none, .none])
    }

    /// A suite bundle on a data root of its own reads `--self-test notification-permission` and `--self-test
    /// request-notification-permission`; one without a data root of its own, or with a relative one, is refused before
    /// it reads either (`SuiteRefusal`, the gate of every suite setting), and a production bundle ignores both, so only
    /// a run on its own folder can ask macOS for the permission.
    @Test func onlyASuiteBundleOnItsOwnDataRootReadsThePermissionSelfTests() throws {
        // Arrange
        let names = ["notification-permission", "request-notification-permission"]
        let folder = ["FABRIC_DATA_ROOT": "/Users/someone/permission-run", "FABRIC_KEYCHAIN_RUN": "suite"]
        let elsewhere: [[String: String]] = [["FABRIC_KEYCHAIN_RUN": "suite"], ["FABRIC_DATA_ROOT": "permission-run", "FABRIC_KEYCHAIN_RUN": "suite"]]

        // Act
        let own = try names.map {
            try AppLaunchOptions.suite(arguments: ["Fabric", "--self-test", $0], environment: Self.isolated([:]), benchmarks: .excluded).selfTest
        }
        let refused = elsewhere.flatMap { environment in
            names.map { name in
                Result { () throws(SuiteRefusal) in
                    try AppLaunchOptions.suite(arguments: ["Fabric", "--self-test", name], environment: environment, benchmarks: .excluded)
                }
            }
        }
        let production = try names.map {
            try AppLaunchOptions.read(bundle: Bundle(for: BundleMarker.self), arguments: ["Fabric", "--self-test", $0], environment: folder, benchmarks: .excluded)
                .selfTest
        }

        // Assert
        #expect(own == [.notificationPermission, .requestNotificationPermission])
        #expect(refused.count == 4)
        for (index, refusal) in refused.enumerated() {
            #expect(throws: index < 2 ? SuiteRefusal.noDataRoot : SuiteRefusal.relativeDataRoot) { try refusal.get() }
        }
        #expect(production == [.none, .none])
    }

    /// The benchmark scenario needs both arguments and a bench build; its seeded root becomes the data root.
    @Test(arguments: [BenchmarkSupport.included, .excluded])
    func perfScenarioNeedsABenchBuildAndUsesItsSeededRoot(benchmarks: BenchmarkSupport) throws {
        // Arrange
        let arguments = ["Fabric", "--perf-scenario", "app.coldLaunch", "--perf-root", "/Users/someone/seeded"]
        let environment = ["FABRIC_DATA_ROOT": "/Users/someone/root"]

        // Act
        let options = try AppLaunchOptions.suite(arguments: arguments, environment: Self.isolated(environment), benchmarks: benchmarks)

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
    @Test func ownerIsAtTheMacOnlyWhenABenchScenarioSaysSo() throws {
        // Arrange
        let scenario = ["Fabric", "--perf-scenario", "app.idleCPU", "--perf-root", "/Users/someone/seeded"]

        // Act
        let present = try AppLaunchOptions.suite(arguments: scenario + ["--perf-owner-present"], environment: Self.isolated([:]), benchmarks: .included)
        let unsaid = try AppLaunchOptions.suite(arguments: scenario, environment: Self.isolated([:]), benchmarks: .included)
        let noScenario = try AppLaunchOptions.suite(arguments: ["Fabric", "--perf-owner-present"], environment: Self.isolated([:]), benchmarks: .included)
        let noBench = try AppLaunchOptions.suite(arguments: scenario + ["--perf-owner-present"], environment: Self.isolated([:]), benchmarks: .excluded)
        let production = try AppLaunchOptions.read(
            bundle: Bundle(for: BundleMarker.self), arguments: scenario + ["--perf-owner-present"], environment: Self.isolated([:]), benchmarks: .included)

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
    @Test func productionBundleNeverOpensTheDriverSocket() throws {
        // Arrange
        let environment = ["FABRIC_DATA_ROOT": "/Volumes/Scratch/acceptance/3/A2/root", SuiteDriverChoice.variable: "/Volumes/Scratch/acceptance/3/A2/root/driver/socket"]

        // Act
        let production = try AppLaunchOptions.read(bundle: Bundle(for: BundleMarker.self), arguments: ["Fabric"], environment: environment, benchmarks: .excluded)
        let suite = try AppLaunchOptions.suite(arguments: ["Fabric"], environment: Self.isolated(environment), benchmarks: .excluded)

        // Assert
        #expect(production.driver == .none)
        #expect(production == .production)
        #expect(
            suite.driver
                == .socket(
                    URL(filePath: "/Volumes/Scratch/acceptance/3/A2/root/driver/socket", directoryHint: .notDirectory),
                    root: URL(filePath: "/Volumes/Scratch/acceptance/3/A2/root", directoryHint: .isDirectory)))
    }

    /// A suite bundle takes the driver's socket only strictly inside a data root of its own: not inside another root,
    /// not outside its root, not the root itself, not a relative path, not one with `.` or `..` parts and not
    /// one inside an account directory.
    @Test func suiteBundleTakesTheDriverSocketOnlyInsideItsDataRoot() throws {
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
        let choices = try refused.map { try AppLaunchOptions.suite(arguments: ["Fabric"], environment: Self.isolated($0), benchmarks: .excluded).driver }

        // Assert
        #expect(choices == Array(repeating: SuiteDriverChoice.none, count: refused.count))
    }

    /// The attention stand-in (`FABRIC_SUITE_ATTENTION`) replaces what the app knows of the person at the Mac, which
    /// decides when read receipts go out, so a production bundle ignores it even on a data root the same environment
    /// gives; a suite bundle on its own data root takes `attended` or `idle`, and nothing else. A suite bundle without
    /// a data root of its own is refused before any setting is read (`AppLaunchRefusalTests`).
    @Test func onlyASuiteBundleOnItsOwnRootTakesTheAttentionStandIn() throws {
        // Arrange
        let attended = Self.isolated([SuiteAttendance.variable: "attended"])
        let idling = Self.isolated([SuiteAttendance.variable: "idle"])
        let unknown = [[SuiteAttendance.variable: "Attended"], [SuiteAttendance.variable: ""], [:]].map(Self.isolated)

        // Act
        let production = try AppLaunchOptions.read(bundle: Bundle(for: BundleMarker.self), arguments: ["Fabric"], environment: attended, benchmarks: .excluded)
        let suite = try AppLaunchOptions.suite(arguments: ["Fabric"], environment: attended, benchmarks: .excluded)
        let idle = try AppLaunchOptions.suite(arguments: ["Fabric"], environment: idling, benchmarks: .excluded)
        let choices = try unknown.map { try AppLaunchOptions.suite(arguments: ["Fabric"], environment: $0, benchmarks: .excluded).attention }

        // Assert
        #expect(production.attention == .observed)
        #expect(production == .production)
        #expect(suite.attention == .standIn(.attended))
        #expect(idle.attention == .standIn(.idle))
        #expect(choices == Array(repeating: SuiteAttentionChoice.observed, count: unknown.count))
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

    /// A report file that is not absolute, a repeated option, an unknown self-test and a call room that is not a room ID
    /// are each ignored, leaving none in place; a relative data root or an empty keychain run refuse the copy
    /// (`AppLaunchRefusalTests`).
    @Test func malformedSuiteSettingsAreIgnored() throws {
        // Arrange
        let environment = Self.isolated(["FABRIC_APP_REPORT": "report.jsonl", "FABRIC_SUITE_CALL": "not a room"])
        let arguments = ["Fabric", "--self-test", "webrtc", "--self-test", "webrtc", "--perf-scenario", "app.coldLaunch"]

        // Act
        let options = try AppLaunchOptions.suite(arguments: arguments, environment: environment, benchmarks: .included)

        // Assert
        #expect(options.root == .folder(URL(filePath: "/Volumes/Scratch/suite/root", directoryHint: .isDirectory)))
        #expect(options.keychain == .testRun("suite"))
        #expect(options.report == .none)
        #expect(options.selfTest == .none)
        #expect(options.scenario == .none)
        #expect(options.registration == .reconcile)
        #expect(options.call == .none)
    }
}

/// A class of this test bundle, whose bundle has no `FabricTestSuite` key.
private final class BundleMarker {}

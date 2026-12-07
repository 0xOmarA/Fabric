package import FabricAccount
package import FabricCore
package import FabricNet
package import FabricPlatform
package import FabricRuntime
package import FabricSearch
package import FabricUI
package import CoreGraphics
package import Foundation

/// The test-suite settings the app role honours after dispatch (backbone 1.4.1 "Test-suite arguments"), read only in a
/// bundle that `scripts/bundle.sh` assembled for a test suite (its `Info.plist` carries `FabricTestSuite`). A
/// production bundle ignores every one of them and runs on its channel's data root and Keychain namespace with agent
/// registration, so a stray argument can never move a user's app onto another root.
///
/// | Setting | Effect |
/// |---------|--------|
/// | `FABRIC_DATA_ROOT=<folder>` (environment, required) | the data root and cache root of the run, as the agent role reads it; never a channel's real folder (`SuiteIsolation`) |
/// | `FABRIC_KEYCHAIN_RUN=<id>` (environment, required) | the Keychain namespace `app.fabric.test.<id>` (EI 4.2), whose items live in the run's keychain file in the data root (`RunKeychain`), never the login keychain |
/// | `FABRIC_APP_REPORT=<file>` (environment) | the suite report: one JSON line per launch milestone (`AppSuiteReport`) |
/// | `--no-agent-registration` (argument, PN 4.4) | the registrar never runs, so a suite never touches the user's Login Items |
/// | `FABRIC_AGENT_LABEL=<label>` (environment, with `FABRIC_DATA_ROOT`) | the registrar runs the agent as a launchd job of that label with its plist in the data root (`AgentJobChoice`), never the bundle's Login Items entry |
/// | `--perf-scenario <name> --perf-root <folder>` (arguments, ES 1.10) | an `app.*` benchmark scenario over the seeded data root `<folder>`; bench bundles only (`BuildIdentity.benchmarks`) |
/// | `--perf-owner-present` (argument, ES-B11) | the owner is at the Mac: `app.idleCPU` may bring the app to the front and send its window to the Dock; without it the scenario refuses to run on screen |
/// | `--self-test webrtc` (argument, ES-S2) | create a WebRTC peer connection, report and exit |
/// | `--self-test media` (argument, CR-W12-88) | decode the bundled ring sound and render it offline with sound, report and exit |
/// | `--self-test delivered-notifications` (argument) | report every notification Notification Center holds for the bundle, with its text, and exit |
/// | `--self-test remove-notifications` (argument) | remove every delivered and pending notification of the bundle, report what is left, and exit |
/// | `--self-test notification-permission` (argument) | report the bundle's notification permission as macOS gives it (status, alerts, alert style), asking nothing, and exit |
/// | `--self-test request-notification-permission` (argument) | ask for the notification permission, which shows the system's prompt while it is undecided, report it, and exit: the one self-test that can prompt, run once while the owner is there |
/// | `FABRIC_SIGN_IN_SERVER=<server>` (environment, ES-S1) | with no account, the sign-in form looks up `<server>` and starts its OAuth sign-in in the system browser sheet, where the owner continues |
/// | `FABRIC_SUITE_BROWSER=loopback`, `FABRIC_SUITE_BROWSER_ACCOUNT=<sub>` (environment) | sign-in opens the loopback browser (`AppBrowser.loopback`) instead of the system browser session: loopback addresses only, continuing as the stand-in provider's account `<sub>` |
/// | `FABRIC_SUITE_CALL=<room ID>` (environment, ES-S5) | once the runtime runs, the shown account places a voice call in that room as soon as it is a one-to-one room |
/// | `FABRIC_SUITE_ATTENTION=attended\|idle` (environment, with `FABRIC_DATA_ROOT`) | a stand-in person replaces the window, session and input facts: `attended` as someone looking at the main window (active, key, recent input), `idle` as nobody; the driver's socket switches it while the app runs (`SuiteAttentionChoice`) |
/// | `FABRIC_SUITE_FRAMES=timer` (environment) | the window's frames come from a 60 Hz timer (`TimerFrameSource`) instead of its display link, so it updates whether or not a display shows it; `watched` keeps the display link and times every refresh of the window's display (`FrameWatch`, row I2's frame time); any other value keeps the display link |
/// | `FABRIC_SUITE_DRIVER=<socket>` (environment, with `FABRIC_DATA_ROOT`) | the acceptance driver's in-app backend listens on that Unix socket, a path inside the data root (`SuiteDriverChoice`) |
/// | `FABRIC_WINDOW_SCREEN=builtin` (environment) | the app never activates itself or bounces its Dock tile to show a destination; its window comes forward within the app (`AppActivationChoice`), so a test copy never takes the person's focus |
/// | `FABRIC_SUITE_CHOOSE=<folder>` (environment) | no open or save panel: an open request answers the folder's files sorted by name, a save request the folder with the suggested name (`FilePanels.folder`) |
/// | `FABRIC_SUITE_LOCATION=<latitude>,<longitude>[,<accuracy>]`, `denied` or `unavailable` (environment) | the position a location message reads, never Core Location; unset, location is restricted (`SuiteLocationChoice`) |
/// | `FABRIC_SUITE_SYSTEM_EVENTS=<prefix>` (environment) | the runner's stand-ins for sleep, wake and the network path, distributed notes under a prefix of the test namespace, come in beside the system's own (`SuiteSystemEvents`; rows E14 and G8); the agent's launchd job is given it too |
/// | `FABRIC_SUITE_FEED=stand-in` (environment) | the camera and the screen send drawn frames (`AppDevices.standInFeed`): one stand-in camera, present and allowed, the frame counter's video, and Share My Screen picks a drawn bright window at once; still no device opened, no prompt, no sound; unset or any other value keeps the silent stand-ins |
/// | `FABRIC_SUITE_HISTORY_FETCH=on\|off` (environment) | the history sync runs (`HistoryFetchChoice`, read once here into `RuntimeEnvironment.historyFetch`); unset or any other value keeps it off in a test copy (production always runs it) |
/// | `FABRIC_SUITE_SEARCH_ENGINE=blind-index\|search-file` (environment) | overrides the Advanced search preference for this launch; the agent's launchd job is given it too |
/// | `FABRIC_SUITE_WINDOW_CAP=<count>` (environment) | a conversation's window grows to that many stored events while they draw too few rows, instead of `TimelineRows.storedCap` (10,000; never under the 400 a window reads), so a row reaches a window's ends ("Older messages", "Newer messages") with a stretch it can seed in seconds; anything but a positive whole number keeps the shipped cap |
/// | `FABRIC_SUITE_WINDOW_SIZE=<width>x<height>` (environment) | the main window opens at that size in points instead of the default, so a runner never moves or resizes it after it shows |
/// | `FABRIC_SUITE_TRUST=<file>` (environment, with `FABRIC_DATA_ROOT`) | the file's certificate authority (PEM or DER), a file strictly inside the data root, is trusted beside the system's anchors for servers on loopback addresses only (`SuiteTrust`, `ServerTrust`): a row's identity server over https with a certificate of its own, without touching the Mac's trust settings |
///
/// None is role-like, so `LaunchRole.parse` ignores them. The activation argument (`--activation <seq>`, PN 1.8.7) is
/// not a suite setting: every bundle reads it (`ActivationArgument`). A suite bundle also plays and captures through
/// silent stand-ins whatever its settings (`AppDevices.silent`), because a test runs it, and opens no system AutoFill list
/// beside its fields (`SuiteAutoFillChoice.off`), which would stand on the owner's screen offering his password manager.
///
/// ```swift
/// let options = try AppLaunchOptions.read(bundle: .main, arguments: CommandLine.arguments, environment: ProcessInfo.processInfo.environment)
/// let paths = try options.paths()
/// ```
nonisolated package struct AppLaunchOptions: Sendable, Equatable {
    /// The `Info.plist` key `bundle.sh --suite` writes.
    package static let suiteKey = "FabricTestSuite"
    /// The argument that turns the registrar off in a suite bundle.
    package static let noAgentRegistration = "--no-agent-registration"
    /// The variable that gives a test copy's conversations a smaller window cap.
    package static let windowCapVariable = "FABRIC_SUITE_WINDOW_CAP"
    /// The variable that opens a test copy's main window at another size.
    package static let windowSizeVariable = "FABRIC_SUITE_WINDOW_SIZE"

    /// Where the data lives.
    package let root: AppDataRoot
    /// Which Keychain items the app uses.
    package let keychain: AppKeychainChoice
    /// Whether the agent registrar runs.
    package let registration: AgentRegistrationChoice
    /// Which background item the registrar registers.
    package let agentJob: AgentJobChoice
    /// Where launch milestones are reported.
    package let report: SuiteReportChoice
    /// The benchmark scenario to run, if any.
    package let scenario: PerfScenarioChoice
    /// The self-test to run instead of the UI, if any.
    package let selfTest: SelfTestChoice
    /// The sign-in the form starts by itself, if any.
    package let signIn: SuiteSignInChoice
    /// The call the app places by itself, if any.
    package let call: SuiteCallChoice
    /// The Mac's devices in the shipping app, silent stand-ins in a suite bundle.
    package let devices: AppDevices
    /// Whether the owner is at the Mac for a scenario that takes the focus (`app.idleCPU`).
    package let attendance: PerfAttendance
    /// The browser session that sign-in and re-authentication open: the system's, or a suite's loopback browser.
    package let browser: AppBrowser
    /// Where the window's frames come from.
    package let frames: SuiteFramesChoice
    /// Whether the acceptance driver's in-app backend listens, and where.
    package let driver: SuiteDriverChoice
    /// Where requests for a file are answered: AppKit's panels, or a suite's folder.
    package let files: FileChoiceSource
    /// Whether a stand-in replaces the window, session and input facts (`FABRIC_SUITE_ATTENTION`, `SuiteAttentionChoice`).
    package let attention: SuiteAttentionChoice
    /// Whether the app may activate itself to show a destination.
    package let activation: AppActivationChoice
    /// Where opened web links go: the default browser, or a test copy's recorder in its data root, so a test copy never
    /// opens this Mac's browser.
    package let links: AppLinkOpening
    /// Where a location message reads this Mac's position.
    package let location: SuiteLocationChoice
    /// Which certificate authorities the app's requests trust: the system's settings alone, or also a test's own for
    /// loopback servers (`SuiteTrust`).
    package let trust: ServerTrust
    /// Whether the runner's stand-ins for sleep, wake and the network path come in beside the system's.
    package let systemEvents: SuiteSystemEvents
    /// Whether the history fetch for search runs: off, unless a suite bundle's `FABRIC_SUITE_HISTORY_FETCH` says `on`.
    package let historyFetch: HistoryFetchChoice
    /// Which engine answers message search: the one production ships, or a test copy's choice.
    package let searchEngine: SearchEngineChoice
    /// Whether the system's AutoFill list may open beside the app's fields: the system's in the shipping app, off in a
    /// test copy (`SuiteAutoFillChoice`).
    package let autoFill: SuiteAutoFillChoice
    /// The most stored events a conversation's window grows to (`FABRIC_SUITE_WINDOW_CAP`); nil keeps the shipped cap.
    package let windowCap: Int?
    /// The size the main window opens at (`FABRIC_SUITE_WINDOW_SIZE`); nil keeps the default.
    package let windowSize: CGSize?

    /// The production options: the channel's root and namespace, registration on, no report, no scenario, no self-test,
    /// no sign-in started by itself, the Mac's devices.
    package static let production = production(searchEngine: .shipped)

    /// The production options with the search setting read at launch.
    private static func production(searchEngine: SearchEngineChoice) -> AppLaunchOptions {
        AppLaunchOptions(
            root: .channel, keychain: .channel, registration: .reconcile, report: .none, scenario: .none, selfTest: .none, signIn: .none, call: .none,
            devices: .system, browser: .system, searchEngine: searchEngine, historyFetch: .shipped)
    }

    /// Options from their parts.
    package init(
        root: AppDataRoot, keychain: AppKeychainChoice, registration: AgentRegistrationChoice, report: SuiteReportChoice, scenario: PerfScenarioChoice,
        selfTest: SelfTestChoice, signIn: SuiteSignInChoice, call: SuiteCallChoice, devices: AppDevices,
        attendance: PerfAttendance = .unattended, agentJob: AgentJobChoice = .bundleItem, browser: AppBrowser = .system,
        frames: SuiteFramesChoice = .display, driver: SuiteDriverChoice = .none, files: FileChoiceSource = .panels,
        attention: SuiteAttentionChoice = .observed, activation: AppActivationChoice = .activates, links: AppLinkOpening = .system, location: SuiteLocationChoice = .system,
        trust: ServerTrust = .system, systemEvents: SuiteSystemEvents = .none, searchEngine: SearchEngineChoice = .shipped,
        autoFill: SuiteAutoFillChoice = .system, historyFetch: HistoryFetchChoice = .suiteDefault, windowCap: Int? = nil,
        windowSize: CGSize? = nil
    ) {
        self.windowCap = windowCap
        self.windowSize = windowSize
        self.searchEngine = searchEngine
        self.autoFill = autoFill
        self.historyFetch = historyFetch
        self.trust = trust
        self.systemEvents = systemEvents
        self.links = links
        self.attention = attention
        self.files = files
        self.activation = activation
        self.root = root
        self.keychain = keychain
        self.registration = registration
        self.agentJob = agentJob
        self.report = report
        self.scenario = scenario
        self.selfTest = selfTest
        self.signIn = signIn
        self.call = call
        self.devices = devices
        self.attendance = attendance
        self.browser = browser
        self.frames = frames
        self.driver = driver
        self.location = location
    }

    /// The options of a process of `bundle` started with `arguments` and `environment`: production unless the bundle
    /// was assembled for a test suite; the benchmark scenario also needs a build that compiled the benchmark arguments
    /// in (`benchmarks`). A suite bundle without a data root and keychain run of its own is refused (`SuiteIsolation`),
    /// never put on the channel's folder or keychain items; `locations` are the channels' real folders it is compared with.
    package static func read(
        bundle: Bundle, arguments: [String], environment: [String: String], benchmarks: BenchmarkSupport = BuildIdentity.benchmarks,
        locations: ChannelLocations = .user, searchPreference: SearchEngineChoice = .shipped
    ) throws(SuiteRefusal) -> AppLaunchOptions {
        guard bundle.object(forInfoDictionaryKey: suiteKey) is String else {
            return production(searchEngine: searchPreference)
        }
        return try suite(arguments: arguments, environment: environment, benchmarks: benchmarks, locations: locations, searchPreference: searchPreference)
    }

    /// The options a suite bundle reads from `arguments` and `environment`; refused without a data root and keychain run
    /// of its own, or with a data root or benchmark root that reaches a channel's real folder under `locations`.
    package static func suite(
        arguments: [String], environment: [String: String], benchmarks: BenchmarkSupport, locations: ChannelLocations = .user,
        searchPreference: SearchEngineChoice = .shipped
    ) throws(SuiteRefusal) -> AppLaunchOptions {
        let isolation = try SuiteIsolation.check(environment: environment, locations: locations)
        let scenario = scenario(in: arguments, benchmarks: benchmarks)
        let root: AppDataRoot
        switch scenario {
        case .scenario(_, let seeded):
            try SuiteIsolation.admit(seeded.path(percentEncoded: false), locations: locations)
            root = .folder(seeded)
        case .none:
            root = .folder(isolation.root)
        }
        let keychain = AppKeychainChoice.testRun(isolation.keychainRun)
        let report: SuiteReportChoice =
            switch environment["FABRIC_APP_REPORT"] {
            case .some(let path) where path.hasPrefix("/"): .file(URL(filePath: path, directoryHint: .notDirectory))
            case .some, .none: .none
            }
        let registration: AgentRegistrationChoice = arguments.dropFirst().contains(noAgentRegistration) ? .skipped : .reconcile
        let signIn: SuiteSignInChoice =
            switch environment["FABRIC_SIGN_IN_SERVER"] {
            case .some(let server) where !server.isEmpty: .oauth(server: server)
            case .some, .none: .none
            }
        let call: SuiteCallChoice =
            switch environment["FABRIC_SUITE_CALL"].flatMap({ try? RoomId($0) }) {
            case .some(let room): .voice(room: room)
            case .none: .none
            }
        let attendance: PerfAttendance =
            switch scenario {
            case .scenario where arguments.dropFirst().contains(PerfAttendance.ownerPresentArgument): .ownerPresent
            case .scenario, .none: .unattended
            }
        let browser: AppBrowser =
            switch environment["FABRIC_SUITE_BROWSER"] {
            case "loopback": .loopback(account: environment["FABRIC_SUITE_BROWSER_ACCOUNT"] ?? "")
            default: .system
            }
        let agentJob: AgentJobChoice =
            switch root {
            case .folder(let folder): .suite(environment: environment, root: folder)
            case .channel: .bundleItem
            }
        let frames = SuiteFramesChoice(environment[SuiteFramesChoice.variable])
        // The stand-in feed is a suite bundle's choice alone, read here on the suite path (never by the shipping app).
        let devices: AppDevices = environment[AppDevices.feedVariable] == "stand-in" ? .standInFeed : .silent
        return AppLaunchOptions(
            root: root, keychain: keychain, registration: registration, report: report, scenario: scenario, selfTest: selfTest(in: arguments),
            signIn: signIn, call: call, devices: devices, attendance: attendance, agentJob: agentJob, browser: browser,
            frames: frames, driver: SuiteDriverChoice(environment[SuiteDriverChoice.variable], root: root),
            files: files(in: environment), attention: SuiteAttentionChoice(environment[SuiteAttendance.variable], root: root),
            activation: WindowScreenRequest.allowsActivation(environment) ? .activates : .withinApp, links: links(in: root),
            location: SuiteLocationChoice(suite: environment[SuiteLocationChoice.variable]), trust: SuiteTrust.trust(environment[SuiteTrust.variable], root: root),
            systemEvents: SuiteSystemEvents(environment[SuiteSystemEvents.variable]),
            searchEngine: SearchEngineChoice(suiteValue: environment[SearchEngineChoice.variable]) ?? searchPreference, autoFill: .off,
            historyFetch: HistoryFetchChoice(suiteValue: environment[HistoryFetchChoice.variable]) ?? .suiteDefault,
            windowCap: environment[windowCapVariable].flatMap { Int($0) }.flatMap { $0 > 0 ? $0 : nil },
            windowSize: environment[windowSizeVariable].flatMap(windowSize(from:)))
    }

    /// The size `value` names as `<width>x<height>` in whole points, nil unless both are positive.
    static func windowSize(from value: String) -> CGSize? {
        let parts = value.split(separator: "x").compactMap { Int($0) }
        guard parts.count == 2, parts.allSatisfy({ $0 > 0 }) else { return nil }
        return CGSize(width: parts[0], height: parts[1])
    }

    /// A test copy's link opener: always the recorder in its own data root, so no row and no click ever opens this Mac's
    /// default browser.
    static func links(in root: AppDataRoot) -> AppLinkOpening {
        switch root {
        case .folder(let folder): .recorded(folder.appending(path: AppLinkOpening.recordFileName, directoryHint: .notDirectory))
        case .channel: .system
        }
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
    /// (`DistributedProcessSignals.namespace(root:)`), so suite runs on one Mac never wake each other.
    package var signalNamespace: String {
        switch root {
        case .channel: DistributedProcessSignals.namespace(root: nil)
        case .folder(let folder): DistributedProcessSignals.namespace(root: folder)
        }
    }

    /// The scenario `--perf-scenario <name> --perf-root <folder>` names, in a build with the benchmark arguments.
    private static func scenario(in arguments: [String], benchmarks: BenchmarkSupport) -> PerfScenarioChoice {
        guard case .included = benchmarks, let name = value(after: "--perf-scenario", in: arguments),
            let root = value(after: "--perf-root", in: arguments), root.hasPrefix("/")
        else {
            return .none
        }
        return .scenario(name: name, root: URL(filePath: root, directoryHint: .isDirectory))
    }

    /// Where a suite bundle's requests for a file are answered: the absolute folder `FABRIC_SUITE_CHOOSE` names, else the
    /// panels.
    private static func files(in environment: [String: String]) -> FileChoiceSource {
        switch environment[FileChoiceSource.variable] {
        case .some(let path) where path.hasPrefix("/"): .folder(URL(filePath: path, directoryHint: .isDirectory))
        case .some, .none: .panels
        }
    }

    /// The self-test `--self-test <case>` names.
    private static func selfTest(in arguments: [String]) -> SelfTestChoice {
        switch value(after: "--self-test", in: arguments) {
        case "webrtc": .webrtc
        case "media": .media
        case "delivered-notifications": .deliveredNotifications
        case "remove-notifications": .removeNotifications
        case "notification-permission": .notificationPermission
        case "request-notification-permission": .requestNotificationPermission
        case .some, .none: .none
        }
    }

    /// The element after the single occurrence of `option`, absent when the option is missing, repeated or last.
    private static func value(after option: String, in arguments: [String]) -> String? {
        let positions = arguments.indices.dropFirst().filter { arguments[$0] == option }
        guard positions.count == 1, let position = positions.first, arguments.index(after: position) < arguments.endIndex else {
            return nil
        }
        return arguments[arguments.index(after: position)]
    }
}

/// Where the app's data lives.
nonisolated package enum AppDataRoot: Sendable, Equatable {
    /// The channel's root under the user's Library.
    case channel
    /// A test suite's folder.
    case folder(URL)
}

/// Which Keychain items the app uses.
nonisolated package enum AppKeychainChoice: Sendable, Equatable {
    /// The channel's namespace.
    case channel
    /// One test run's namespace, `app.fabric.test.<id>`.
    case testRun(String)
}

/// Whether the agent registrar runs at launch (PN 1.2.3).
nonisolated package enum AgentRegistrationChoice: Sendable, Equatable {
    /// It reconciles at every launch and when the preference or the account set changes.
    case reconcile
    /// It never runs (suite bundles started with `--no-agent-registration`).
    case skipped
}

/// Where a suite bundle reports its launch milestones.
nonisolated package enum SuiteReportChoice: Sendable, Equatable {
    /// Nowhere (every production bundle).
    case none
    /// One JSON line per milestone appended to this file.
    case file(URL)
}

/// The `app.*` benchmark scenario a bench bundle runs (ES 1.10).
nonisolated package enum PerfScenarioChoice: Sendable, Equatable {
    /// None: the app runs normally.
    case none
    /// The scenario of this name over the data root at `root`, whose results are written beside it.
    case scenario(name: String, root: URL)
}

/// Whether the owner is at the Mac for a bench scenario that takes the focus: `app.idleCPU` brings the app to the front,
/// floats a window over it and sends it to the Dock, which no unattended run may do (the owner works on another display
/// and keeps the focus). Only the launcher the owner starts by hand passes `--perf-owner-present`.
nonisolated package enum PerfAttendance: Sendable, Equatable {
    /// Nobody said the owner is there: a scenario that would take the focus refuses to run on screen.
    case unattended
    /// The owner is at the Mac.
    case ownerPresent

    /// The argument that says the owner is at the Mac.
    package static let ownerPresentArgument = "--perf-owner-present"
}

/// The sign-in a suite bundle's form starts by itself (ES-S1), so the `gui` check needs the owner only in the system
/// browser sheet.
nonisolated package enum SuiteSignInChoice: Sendable, Equatable {
    /// None: the form waits for the user.
    case none
    /// Look up `server` and start its OAuth sign-in.
    case oauth(server: String)
}

/// The browser session sign-in and re-authentication open (OAuth, single sign-on, fallback pages).
nonisolated package enum AppBrowser: Sendable, Equatable {
    /// The system browser session (`ASWebAuthenticationSession`, which opens the default browser): every production
    /// bundle, and a suite bundle that names no other.
    case system
    /// A suite bundle's loopback browser (`FABRIC_SUITE_BROWSER=loopback`): it loads only loopback addresses, follows the
    /// homeserver's redirects, continues as the stand-in identity provider's account `account`
    /// (`FABRIC_SUITE_BROWSER_ACCOUNT`, its `sub`) and approves, so the acceptance runner signs in through the browser
    /// methods without a browser (`LoopbackBrowser`).
    case loopback(account: String)
}

/// The call a suite bundle places by itself (ES-S5), so the `gui` check needs no click.
nonisolated package enum SuiteCallChoice: Sendable, Equatable {
    /// None.
    case none
    /// A voice call in this room, to its other member.
    case voice(room: RoomId)
}

/// Where a window's frames come from: its display link in every production bundle, a timer in a suite bundle that
/// asks for one, so the acceptance runner can read a window no display shows.
nonisolated package enum SuiteFramesChoice: Sendable, Equatable {
    /// The window's display link (`DisplayLinkFrameSource`): refreshes only while a display shows the window.
    case display
    /// A 60 Hz timer (`TimerFrameSource`): refreshes whether or not a display shows the window.
    case timer
    /// The window's display link, and a second one that times every refresh of its display and logs how many came late
    /// (`FrameWatch`): row I2's frame time, read from the unified log.
    case watchedDisplay

    /// The environment variable.
    package static let variable = "FABRIC_SUITE_FRAMES"
    /// Its value that selects the timer.
    package static let timerValue = "timer"
    /// Its value that selects the watched display link.
    package static let watchedValue = "watched"

    /// The choice `value` names: exactly `timer` or `watched`, the display link for anything else or nothing.
    package init(_ value: String?) {
        switch value {
        case Self.timerValue: self = .timer
        case Self.watchedValue: self = .watchedDisplay
        default: self = .display
        }
    }
}

/// Whether a suite bundle answers the acceptance driver's requests itself (`scripts/acceptance/axdrive.swift --in-app`):
/// while the login session is locked, macOS hands an outside process none of the app's windows through Accessibility,
/// so the runner asks the app to walk its own accessibility tree instead (`SuiteDriverListener`). The socket can press
/// any control, so only a suite bundle reads the setting (`AppLaunchOptions.read`), only on a data root of its own, and
/// only for a path strictly inside that root; the listener checks the bundle's suite mark again before it binds.
nonisolated package enum SuiteDriverChoice: Sendable, Equatable {
    /// No socket: every production bundle, and a suite bundle without the setting or with one outside its data root.
    case none
    /// Listen on the Unix socket at `socket`, inside the data root `root`.
    case socket(URL, root: URL)

    /// The environment variable that names the socket.
    package static let variable = "FABRIC_SUITE_DRIVER"

    /// The choice `value` names for a run on `root`: a socket only for an absolute path without `.` or `..` parts
    /// strictly inside a data root of the suite's own and outside its account directories.
    package init(_ value: String?, root: AppDataRoot) {
        guard case .folder(let folder) = root, let value, value.hasPrefix("/") else {
            self = .none
            return
        }
        let parts = value.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
        let base = folder.path(percentEncoded: false)
        let prefix = base.hasSuffix("/") ? base : base + "/"
        guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }), value.hasPrefix(prefix), value.count > prefix.count,
            !value.dropFirst(prefix.count).hasPrefix("accounts/")
        else {
            self = .none
            return
        }
        self = .socket(URL(filePath: value, directoryHint: .notDirectory), root: folder)
    }
}

/// The certificate authority a test copy trusts beside the system's for servers on loopback addresses
/// (`FABRIC_SUITE_TRUST`): a row serves its identity server over https with a certificate its own authority signed, in
/// its own folder, and the copy trusts that authority for loopback hosts only (`ServerTrust`). Only a suite bundle reads
/// the setting (`AppLaunchOptions.read`), only for a file strictly inside its own data root; the Mac's trust settings
/// and keychains are never read or changed.
nonisolated package enum SuiteTrust {
    /// The environment variable that names the authority's file.
    package static let variable = "FABRIC_SUITE_TRUST"

    /// The trust `value` names for a run on `root`: the system's settings and the authority in the file at `value`, an
    /// absolute path without `.` or `..` parts strictly inside a data root of the suite's own; the system's settings
    /// alone for anything else, a file `read` cannot read, or one that holds no certificate.
    package static func trust(_ value: String?, root: AppDataRoot, read: (URL) -> Data? = { try? Data(contentsOf: $0) }) -> ServerTrust {
        guard case .folder(let folder) = root, let value, value.hasPrefix("/") else {
            return .system
        }
        let parts = value.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
        let base = folder.path(percentEncoded: false)
        let prefix = base.hasSuffix("/") ? base : base + "/"
        guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }), value.hasPrefix(prefix), value.count > prefix.count,
            let bytes = read(URL(filePath: value, directoryHint: .notDirectory)), let trust = try? ServerTrust(loopbackAuthority: bytes)
        else {
            return .system
        }
        return trust
    }
}

/// The self-test a suite bundle runs instead of the UI (ES-S2; CR-W12-88).
nonisolated package enum SelfTestChoice: Sendable, Equatable {
    /// None.
    case none
    /// Create an `RTCPeerConnectionFactory` and a peer connection, report, exit.
    case webrtc
    /// Decode the bundled ring sound and render it through an offline `AVAudioEngine`, report, exit: media playback in
    /// the hardened bundle, with no device opened.
    case media
    /// Report every notification Notification Center holds for the bundle, with its text, exit: what a check of the real
    /// app reads of what macOS delivered.
    case deliveredNotifications
    /// Remove every delivered and pending notification of the bundle, report what the center still lists, exit: how a
    /// check of the real app takes away what it caused.
    case removeNotifications
    /// Report the bundle's notification permission as macOS gives it, asking nothing, exit: how a notification check
    /// learns at its start whether the test identity may post.
    case notificationPermission
    /// Ask for the notification permission, which shows the system's prompt while it is undecided, report it, exit: the
    /// one self-test that can prompt, run once while the owner is there to answer.
    case requestNotificationPermission
}

/// The suite setting that picks the source.
nonisolated extension FileChoiceSource {
    /// The environment variable that names a suite bundle's folder.
    package static let variable = "FABRIC_SUITE_CHOOSE"
}

/// Whether the app activates itself to show a destination (a clicked notification, an opened link, the Dock's New
/// Message): always in the shipping app; in a test copy only while its run allows the person's focus to be taken
/// (`WindowScreenRequest.allowsActivation`), never while it asks for the built-in display.
nonisolated package enum AppActivationChoice: Sendable, Equatable {
    /// `NSApp.activate()`, and a Dock bounce when macOS refuses.
    case activates
    /// Neither: the window comes forward within the app only.
    case withinApp
}

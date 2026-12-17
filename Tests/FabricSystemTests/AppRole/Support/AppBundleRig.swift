import AppKit
import CryptoKit
import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricPlatform
import FabricProtocol
import FabricRichText
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratch
import FabricTestStore
import FabricTestTime
import Foundation

/// The app role of the real bundle in the `gui` suite (ES 4.3; PN-S40, C100): `Fabric.app` assembled by `scripts/bundle.sh
/// --suite gui` and launched through LaunchServices on a scratch data
/// root and a test-run Keychain namespace, with the registrar off (`--no-agent-registration`) and its launch milestones
/// in a suite report (`FABRIC_APP_REPORT`), all honoured only by suite bundles (backbone 1.4.1).
///
/// A launch is the acceptance runner's (`axdrive launch`, scripts/acceptance/kit.py `Row.launch`): a new instance that
/// LaunchServices never activates and never adds to Recent Items, its windows on the built-in display, its frames from
/// the suite bundle's timer, a stand-in person who is not there (`FABRIC_SUITE_ATTENTION=idle`, so the copy never reads
/// the Mac's own input, lock or sleep), and its Library folders in a scratch home (`CFFIXED_USER_HOME`). Its secrets stay
/// in the root's keychain file (`RunKeychain`) and it quits through its own quit path (`quitAwaitingExit`), never an
/// Apple event.
enum AppBundleRig {
    /// Assembles the suite bundle `suite` into a folder of the running test's scratch scope.
    static func assemble(suite: String) throws -> GuiAgentBundle {
        guard suite != "gui" else {
            return try GuiAgentBundle.assemble()
        }
        let output = try TestScratch.newFolder(named: "\(suite)-bundle")
        let script = HarnessEnvironment.current.repositoryRoot.appending(path: "scripts/bundle.sh")
        let outcome = try ToolRun.run(
            script.path(percentEncoded: false),
            ["--suite", suite, "--output", output.path(percentEncoded: false), "--scratch-path", GuiSuite.buildFolder.path(percentEncoded: false)])
        guard outcome.status == 0 else {
            throw AgentRigError.tool("bundle.sh --suite \(suite) exited \(outcome.status): \(outcome.standardError)")
        }
        let app = output.appending(path: "Fabric.app", directoryHint: .isDirectory)
        return GuiAgentBundle(app: app, build: try GuiAgentBundle.build(of: app))
    }

    /// Launches a new instance of `bundle` through LaunchServices on `root`, opening `urls`, reporting to `report`, with
    /// the suite settings of `environment` added and the run's signpost switch passed on (LaunchServices gives the app
    /// none of this process's environment). Copies open in the background. Only the explicitly opted-in foreground
    /// launch check requests activation on its isolated desktop.
    @MainActor
    static func open(
        _ bundle: GuiAgentBundle, root: URL, keychainRun: String, report: URL, urls: [URL] = [], arguments: [String] = [],
        environment: [String: String] = [:], foreground: Bool = false
    ) async throws -> NSRunningApplication {
        if foreground {
            guard GuiSuite.isOptedIn, GuiSuite.mayTakeTheScreen,
                ProcessInfo.processInfo.environment["FABRIC_TEST_FOREGROUND_LAUNCH"] == "1" else {
                throw AgentRigError.tool("foreground launch requires an explicitly enabled GUI session")
            }
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.activates = foreground
        configuration.addsToRecentItems = false
        configuration.arguments = try launchArguments(arguments)
        configuration.environment = try launchEnvironment(root: root, keychainRun: keychainRun, report: report).merging(environment) { _, added in added }
        if urls.isEmpty {
            return try await NSWorkspace.shared.openApplication(at: bundle.app, configuration: configuration)
        }
        return try await NSWorkspace.shared.open(urls, withApplicationAt: bundle.app, configuration: configuration)
    }

    /// A copy's launch arguments in the order that leaves AppKit nothing to open as a file (`scripts/suite-launch-arguments`
    /// header): the shared `-Key value` settings, the quit sheet's silenced reasons, the caller's own arguments, and the
    /// flag that takes no value last. Throws when the list would still leave something over, naming it.
    static func launchArguments(_ arguments: [String]) throws -> [String] {
        let launch = try suiteLaunchArguments() + quitSheetSilenced + arguments + ["--no-agent-registration"]
        let strays = appKitStrays(launch)
        guard strays.isEmpty else {
            throw AgentRigError.tool("AppKit would open \(strays) as files from the launch arguments \(launch)")
        }
        return launch
    }

    /// What AppKit would open as files from launch `arguments`: it reads an argument that starts with "-" as a key and the
    /// next argument, whatever it is, as its value, and anything else as a file to open (row A9, 2026-11-17).
    static func appKitStrays(_ arguments: [String]) -> [String] {
        var strays: [String] = []
        var index = 0
        while index < arguments.count {
            if arguments[index].hasPrefix("-") {
                index += 2
            } else {
                strays.append(arguments[index])
                index += 1
            }
        }
        return strays
    }

    /// The arguments every launch of a test copy passes (`scripts/suite-launch-arguments`, one per line, `#` lines left
    /// out): AutoFill off, as real launch arguments AppKit reads as the process's own defaults.
    static func suiteLaunchArguments() throws -> [String] {
        let file = HarnessEnvironment.current.repositoryRoot.appending(path: "scripts/suite-launch-arguments")
        return try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }

    /// The quit sheet's reasons about the background agent and the notification permission (PN 1.10.4), silenced for a
    /// launched copy as "Don't ask again" silences them, through AppKit's argument defaults (`-FabricQuitSheetSilenced`,
    /// the key `DefaultsQuitSuppression` reads): a copy runs without its own agent registration
    /// (`--no-agent-registration`) and under an identifier that never asked for permission, so it would ask on every
    /// quit, and nothing here may answer a sheet. The sheet itself is the acceptance rows' to check.
    static let quitSheetSilenced = [
        "-FabricQuitSheetSilenced",
        "(loginItemNeedsApproval, agentNotRunning.registerFailed, agentNotRunning.noLiveAgent, agentOutdated, "
            + "notificationsNotAuthorized.notDetermined, notificationsNotAuthorized.denied)",
    ]

    /// The settings of a launched copy, as the acceptance runner gives its copies (`Row.launch_environment`): the data root,
    /// the keychain run, the report, the run's forwarded settings, then the built-in display, the timer's frames, the
    /// stand-in person who is not there and a scratch home for its Library folders, whatever the run forwarded.
    static func launchEnvironment(root: URL, keychainRun: String, report: URL) throws -> [String: String] {
        let home = try TestScratch.newFolder(named: "copy-home")
        return [
            "FABRIC_DATA_ROOT": root.path(percentEncoded: false), "FABRIC_KEYCHAIN_RUN": keychainRun, "FABRIC_APP_REPORT": report.path(percentEncoded: false),
        ].merging(LaunchForwarding.variables()) { _, forwarded in forwarded }.merging([
            WindowScreenRequest.variable: WindowScreenRequest.builtin, "FABRIC_SUITE_FRAMES": "timer", "FABRIC_SUITE_ATTENTION": "idle",
            "CFFIXED_USER_HOME": home.path(percentEncoded: false),
        ]) { _, fixed in fixed }
    }

    /// Asks the copy running on `root` to quit and returns once `application` has terminated. The request is the one the
    /// agent passes on when a quit reaches it (`quitRequested`, posted on the root's signal namespace,
    /// `DistributedProcessSignals.namespace(root:)`), which the app answers as its Quit menu item (`NSApplication.terminate`),
    /// so the delegate and the quit sheet decide as for any quit. Never `NSRunningApplication.terminate()`: that sends the
    /// quit Apple event without the no-consent flag, so macOS may ask the person at the Mac for Automation consent. The
    /// copies of every other root, the channel's roles included, never see it. No deadline: an app that never quits leaves
    /// the wait to the runner's watchdog.
    @MainActor
    static func quitAwaitingExit(_ application: NSRunningApplication, root: URL) async {
        let namespace = DistributedProcessSignals.namespace(root: URL(filePath: root.path(percentEncoded: false), directoryHint: .isDirectory))
        await awaitExit(application, after: { DistributedProcessSignals(namespace: namespace).post(.quitRequested) })
    }

    /// The environment of a self-test started directly from the bundle's executable (`--self-test webrtc|media`): a
    /// scratch data root and a test-run keychain of its own, which every test copy needs or it refuses to start
    /// (`SuiteIsolation`), a scratch home for its Library folders, the report file and `added`.
    static func selfTestEnvironment(report: URL, adding added: [String: String] = [:]) throws -> [String: String] {
        [
            "FABRIC_DATA_ROOT": try TestScratch.newFolder(named: "selftest-root").path(percentEncoded: false),
            "FABRIC_KEYCHAIN_RUN": "selftest-\(UUID().uuidString.prefix(8).lowercased())", "FABRIC_APP_REPORT": report.path(percentEncoded: false),
            "CFFIXED_USER_HOME": try TestScratch.newFolder(named: "selftest-home").path(percentEncoded: false),
        ].merging(added) { _, added in added }
    }

    /// Removes the scratch bundle from the LaunchServices database, so LaunchServices never launches a stale copy.
    static func unregister(_ bundle: GuiAgentBundle) {
        let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
        _ = try? ToolRun.run(lsregister, ["-u", bundle.app.path(percentEncoded: false)])
    }
}

/// The suite report of one launch (`FABRIC_APP_REPORT`): one JSON object per line, as `SuiteReportFile` writes it.
struct AppReport: Sendable {
    let file: URL

    /// A report file of the running test's scratch scope.
    static func make(named name: String) throws -> AppReport {
        AppReport(file: try TestScratch.newFolder(named: "app-report").appending(path: "\(name).jsonl"))
    }

    /// The report's lines so far.
    func lines() -> [JSONView] {
        guard let data = try? Data(contentsOf: file) else {
            return []
        }
        return data.split(separator: UInt8(ascii: "\n")).compactMap { try? JSONDocument.parse(Array($0)).root }
    }

    /// The `event` members of every line, in order.
    var events: [String] {
        lines().compactMap { try? $0.decode(String.self, at: "event") }
    }
}

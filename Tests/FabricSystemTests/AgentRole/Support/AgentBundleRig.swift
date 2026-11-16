import FabricCore
import FabricJSON
import FabricNotify
import FabricRuntime
import FabricStore
import FabricTestHarness
import FabricTestScratch
import Foundation
import Testing

/// The bundled agent of the bundle checks (ES-S6 of ES 4.3; PN-P7, BB-A28, PN-S28, PN-S28b, PN-S35, PN-S36): the real
/// `Fabric.app` assembled by `scripts/bundle.sh --suite gui`, its executable started by launchd in the agent role from a
/// plist rendered like the bundle's own (`ProgramArguments` of the checked-in template) under a scratch label, on a
/// scratch data root and a test-run Keychain namespace (`FABRIC_DATA_ROOT`, `FABRIC_KEYCHAIN_RUN`, honoured only by suite
/// bundles, backbone 1.4.1).
///
/// The account is signed in by an app-role `FabricHost` of the scenario, which writes its sealing item to the root's
/// keychain file (`host-keychain.json`) under `app.fabric.test.host`; a suite bundle started with that keychain run reads
/// the same file (`RunKeychain`), so nothing reaches the login keychain. The rig writes the registration stamp naming the
/// scratch bundle and leaves the preference `on`. The agent's job is a scratch launchd job of the user's session under
/// a label of the tests channel, as the acceptance runner's instance jobs are; nothing is registered through Service
/// Management. The bundle carries an identifier no run asked for notification permission
/// (`scripts/lib/gui-bundle.sh`), so nothing the agent posts reaches the screen.
enum GuiSuite {
    /// True only inside the opted-in `gui` suite.
    static var isOptedIn: Bool {
        ProcessInfo.processInfo.environment["FABRIC_OPT_IN_SUITE"] == "gui"
    }

    /// Whether the run leaves the suite free to take the screen: false while it asks for the built-in display
    /// (`FABRIC_WINDOW_SCREEN=builtin`, which the machine queue sets while the owner works at the Mac).
    static var mayTakeTheScreen: Bool {
        WindowScreenRequest.allowsActivation(ProcessInfo.processInfo.environment)
    }

    /// The SwiftPM build folder of the suite's assemblies, outside the outer `swift test`'s locked folder: used only by a
    /// run that names no assembled bundle (`assembled`), such as `scripts/test.sh report --opt-in`.
    static let buildFolder = HarnessEnvironment.current.repositoryRoot.appending(path: "build/gui-swiftpm", directoryHint: .isDirectory)

    /// The gui-suite bundle `scripts/test.sh` and `scripts/test-target.sh` assembled for this run from its own build
    /// (`scripts/lib/gui-bundle.sh`, `FABRIC_GUI_BUNDLE`), which every check copies; nil when the run named none.
    static var assembled: URL? {
        guard let path = ProcessInfo.processInfo.environment["FABRIC_GUI_BUNDLE"], !path.isEmpty else {
            return nil
        }
        return URL(filePath: path, directoryHint: .isDirectory)
    }
}

extension Trait where Self == ConditionTrait {
    /// The trait of the bundle checks that need the owner at the Mac: skipped while the run asks for the built-in display
    /// (`GuiSuite.mayTakeTheScreen`), which the machine queue always does. They take the person's focus (a second launch
    /// activates the first instance), need a person (the system browser sheet of a sign-in) or attach to a process
    /// (`heap`, `sample`), so they run only when he starts `scripts/test.sh gui --opt-in` at the Mac outside the queue;
    /// each is named in scripts/expected-skips.txt and docs/ACCEPTANCE.md ("Checks that need the owner"). Every other
    /// bundle check runs in the system or gui step (`FocusSourceTests`, FabricToolingTests).
    static var skippedUnderTheScreenRequest: Self {
        .enabled(
            "skipped(windowOffTheBuiltInDisplay): the gui suite takes the person's focus and shows notifications and dialogs on the main display, and the run asks for the built-in display"
        ) {
            GuiSuite.mayTakeTheScreen
        }
    }
}

/// One assembled suite bundle.
struct GuiAgentBundle: Sendable {
    /// The bundle.
    let app: URL
    /// Its `FabricBuildID`.
    let build: BuildStamp

    /// The `gui` suite bundle, signed as `signing` says, in a folder of the running test's scratch scope: a clone of the
    /// run's assembled bundle (`GuiSuite.assembled`), signed again only for `.debuggable`; without one, assembled anew.
    static func assemble(_ signing: GuiBundleSigning = .production) throws -> GuiAgentBundle {
        let output = try TestScratch.newFolder(named: "gui-bundle")
        if let assembled = GuiSuite.assembled {
            let app = output.appending(path: "Fabric.app", directoryHint: .isDirectory)
            _ = try ToolRun.require("/bin/cp", ["-cR", assembled.path(percentEncoded: false), app.path(percentEncoded: false)])
            if case .debuggable = signing {
                let script = HarnessEnvironment.current.repositoryRoot.appending(path: "scripts/bundle.sh").path(percentEncoded: false)
                _ = try ToolRun.require(script, ["sign", app.path(percentEncoded: false)] + signing.arguments)
            }
            return GuiAgentBundle(app: app, build: try build(of: app))
        }
        let script = HarnessEnvironment.current.repositoryRoot.appending(path: "scripts/bundle.sh")
        let arguments = ["--suite", "gui", "--output", output.path(percentEncoded: false), "--scratch-path", GuiSuite.buildFolder.path(percentEncoded: false)]
        let outcome = try ToolRun.run(script.path(percentEncoded: false), arguments + signing.arguments)
        guard outcome.status == 0 else {
            throw AgentRigError.tool("bundle.sh --suite gui exited \(outcome.status): \(outcome.standardError)")
        }
        let app = output.appending(path: "Fabric.app", directoryHint: .isDirectory)
        return GuiAgentBundle(app: app, build: try build(of: app))
    }

    /// The bundle's `CFBundleIdentifier`, read from disk.
    var identifier: String {
        get throws {
            let outcome = try ToolRun.require(
                "/usr/bin/plutil", ["-extract", "CFBundleIdentifier", "raw", "-o", "-", app.appending(path: "Contents/Info.plist").path(percentEncoded: false)])
            return outcome.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// The bundled agent-access bridge, `Contents/Helpers/fabric-mcp` (agent access 3.2).
    var bridge: URL {
        app.appending(path: "Contents/Helpers/fabric-mcp")
    }

    /// The `FabricBuildID` of the bundle at `app`, read from disk.
    static func build(of app: URL) throws -> BuildStamp {
        let outcome = try ToolRun.run("/usr/bin/plutil", ["-extract", "FabricBuildID", "raw", "-o", "-", app.appending(path: "Contents/Info.plist").path()])
        let text = outcome.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = Array(text.utf8)
        guard outcome.status == 0, digits.count == 32 else {
            throw AgentRigError.tool("the bundle has no FabricBuildID")
        }
        var bytes: [UInt8] = []
        for index in stride(from: 0, to: 32, by: 2) {
            guard let byte = UInt8(String(decoding: digits[index..<index + 2], as: UTF8.self), radix: 16) else {
                throw AgentRigError.tool("FabricBuildID \(text) is not hex")
            }
            bytes.append(byte)
        }
        return BuildStamp(bytes: bytes)
    }

    /// Sets a new random `FabricBuildID` in the bundle on disk and re-signs it through `bundle.sh sign`, as an update
    /// installed in place would leave it; returns the new build.
    func installUpdateInPlace() throws -> BuildStamp {
        let hex = (0..<16).map { _ in UInt8.random(in: .min ... .max) }.map { $0 < 16 ? "0" + String($0, radix: 16) : String($0, radix: 16) }.joined()
        let plist = app.appending(path: "Contents/Info.plist").path(percentEncoded: false)
        _ = try ToolRun.require("/usr/bin/plutil", ["-replace", "FabricBuildID", "-string", hex, plist])
        let script = HarnessEnvironment.current.repositoryRoot.appending(path: "scripts/bundle.sh").path(percentEncoded: false)
        _ = try ToolRun.require(script, ["sign", app.path(percentEncoded: false)])
        return try Self.build(of: app)
    }
}

/// How `scripts/bundle.sh` signs a `gui` suite bundle (backbone 1.4, CR-W12-88).
enum GuiBundleSigning: Sendable {
    /// As a production bundle: the hardened runtime and exactly `Packaging/Fabric.entitlements`.
    case production
    /// `--debuggable`: the same plus `get-task-allow`, so `heap` and `sample` can read the hardened agent's writable
    /// memory (BB-A28's bundle variant); a production signature lets them read only its readonly memory.
    case debuggable

    /// The arguments `bundle.sh` takes for it.
    var arguments: [String] {
        switch self {
        case .production: []
        case .debuggable: ["--debuggable"]
        }
    }
}

/// The agent's launchd job: a plist with the template's `ProgramArguments` (the bundle's executable and
/// `LaunchRole.agentArgument`) under a scratch label, loaded with `launchctl bootstrap` into the user's GUI domain and
/// removed with `launchctl bootout`.
final class AgentJob: Sendable {
    /// The job's label.
    let label: String
    /// The rendered plist.
    let plist: URL

    /// Renders the job of `bundle` on `root`, Keychain run `keychainRun`, with the template's environment
    /// (`AgentLaunchEnvironment`, the agent's allocator mode), the window-screen request and signpost switch of `run`
    /// (`LaunchForwarding`, this process's environment by default: launchd passes none of the run's environment on, and
    /// the agent forwards them to the UI roles it launches) and `environment` added, declaring `machServices` as the
    /// bundle's own plist declares its agent-access service (`<bundle id>.mcp`, agent access 3.4).
    init(
        bundle: GuiAgentBundle, root: URL, keychainRun: String, keepAlive: Bool, environment: [String: String] = [:], machServices: [String] = [],
        run: [String: String] = WindowScreenRequest.currentEnvironment()
    ) throws {
        label = Channel.tests.bundleIdentifier + ".guitest." + UUID().uuidString.lowercased()
        plist = try TestScratch.newFolder(named: "agent-job").appending(path: "\(label).plist")
        let executable = bundle.app.appending(path: "Contents/MacOS/Fabric").path(percentEncoded: false)
        let variables = try AgentLaunchEnvironment.variables()
            .merging(["FABRIC_DATA_ROOT": root.path(percentEncoded: false), "FABRIC_KEYCHAIN_RUN": keychainRun]) { _, new in new }
            .merging(LaunchForwarding.variables(from: run)) { _, new in new }
            .merging(environment) { _, new in new }
        var job: [String: Any] = [
            "Label": label, "ProgramArguments": [executable, LaunchRole.agentArgument], "EnvironmentVariables": variables,
            "RunAtLoad": true, "KeepAlive": keepAlive, "ProcessType": "Standard", "LimitLoadToSessionType": "Aqua",
        ]
        if !machServices.isEmpty {
            job["MachServices"] = Dictionary(uniqueKeysWithValues: machServices.map { ($0, true) })
        }
        try PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0).write(to: plist)
    }

    /// The user's GUI domain.
    private var domain: String {
        "gui/\(getuid())"
    }

    /// Loads the job; launchd starts the agent at once (`RunAtLoad`).
    func start() throws {
        _ = try ToolRun.require("/bin/launchctl", ["bootstrap", domain, plist.path(percentEncoded: false)])
    }

    /// Removes the job; launchd sends `SIGTERM` and the agent stops.
    func stop() {
        _ = try? ToolRun.run("/bin/launchctl", ["bootout", "\(domain)/\(label)"])
    }

    /// The job's running pid, if launchd reports one.
    func pid() throws -> Int32? {
        let outcome = try ToolRun.run("/bin/launchctl", ["print", "\(domain)/\(label)"])
        guard outcome.status == 0 else {
            return nil
        }
        for line in outcome.standardOutput.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("pid = "), let pid = Int32(trimmed.dropFirst(6)) {
                return pid
            }
        }
        return nil
    }
}

/// The scenario's root prepared for the bundled agent: the stamp naming the scratch bundle, and `agent.sqlite` read for
/// the agent's status. The account's sealing item stays in the root's keychain file, where the host wrote it and where a
/// suite bundle started with `keychainRun` reads it (`RunKeychain`); nothing is copied into the login keychain.
struct AgentRoot: Sendable {
    /// The data root.
    let root: URL

    /// The Keychain run of every host of a root (`FabricHost` writes under `app.fabric.test.host`).
    static let keychainRun = "host"

    /// Prepares `root` for an agent of `bundle`: checks that the host left its keychain file holding an item, and writes
    /// the stamp.
    static func prepare(_ root: URL, for bundle: GuiAgentBundle) async throws -> AgentRoot {
        let file = root.appending(path: "host-keychain.json")
        let document = try JSONDocument.parse(Array(try Data(contentsOf: file)))
        guard try !document.root.member("items").elements().isEmpty else {
            throw AgentRigError.tool("the host left no item in \(file.path(percentEncoded: false))")
        }
        let paths = FabricPaths(root: root)
        let preferences = try await DevicePreferences.open(paths, profile: .host, signals: LocalOnlySignals())
        try await preferences.writeStamp(RegistrationStamp(build: bundle.build, path: BundlePath(bundle.app)))
        return AgentRoot(root: root)
    }

    /// The agent's status row, once one is written.
    func status() async throws -> AgentStatusRead {
        try await AgentStatusStore.open(FabricPaths(root: root), profile: .host).status()
    }

    /// Nothing outside the root to remove: kept so a scenario's teardown reads the same.
    func cleanUp() {}
}

/// One generic-password item copied into the login keychain with `security`, readable by any application (`-A`), so the
/// agent reads it without a dialog.
struct KeychainCopy: Sendable {
    /// `kSecAttrService`.
    let service: String
    /// `kSecAttrAccount`.
    let account: String
    /// The value, hex.
    let hex: String

    /// Adds the item.
    func place() throws {
        _ = try ToolRun.require("/usr/bin/security", ["add-generic-password", "-U", "-A", "-s", service, "-a", account, "-X", hex])
    }

    /// Deletes the item.
    func remove() {
        _ = try? ToolRun.run("/usr/bin/security", ["delete-generic-password", "-s", service, "-a", account])
    }
}

/// Runs a tool to completion with its output in files of the running test's scratch scope.
enum ToolRun {
    /// What a finished tool produced.
    struct Outcome: Sendable {
        /// The exit status.
        let status: Int32
        /// Standard output.
        let standardOutput: String
        /// Standard error.
        let standardError: String
    }

    /// Runs `path` with `arguments`.
    static func run(_ path: String, _ arguments: [String], environment: [String: String] = [:]) throws -> Outcome {
        let folder = try TestScratch.newFolder(named: "tool-output")
        let output = folder.appending(path: "stdout")
        let error = folder.appending(path: "stderr")
        try Data().write(to: output)
        try Data().write(to: error)
        let process = Process()
        process.executableURL = URL(filePath: path)
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.filter { $0.key != "FABRIC_SCRATCH_PATH" }
            .merging(["TMPDIR": folder.path(percentEncoded: false)]) { _, new in new }.merging(environment) { _, new in new }
        let outputHandle = try FileHandle(forWritingTo: output)
        let errorHandle = try FileHandle(forWritingTo: error)
        process.standardOutput = outputHandle
        process.standardError = errorHandle
        process.standardInput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        try outputHandle.close()
        try errorHandle.close()
        return Outcome(
            status: process.terminationStatus, standardOutput: try String(contentsOf: output, encoding: .utf8),
            standardError: try String(contentsOf: error, encoding: .utf8))
    }

    /// Runs `path` and fails unless it exits 0.
    static func require(_ path: String, _ arguments: [String]) throws -> Outcome {
        let outcome = try run(path, arguments)
        guard outcome.status == 0 else {
            throw AgentRigError.tool("\(path) \(arguments.joined(separator: " ")) exited \(outcome.status): \(outcome.standardError)")
        }
        return outcome
    }
}

/// Why the rig failed.
enum AgentRigError: Error, CustomStringConvertible {
    /// A tool or script failed.
    case tool(String)

    /// The failure's text.
    var description: String {
        switch self {
        case .tool(let text): text
        }
    }
}

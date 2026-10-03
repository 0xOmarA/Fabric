import Foundation

/// The platform suite's bundle under PN's scratch identifier `app.fabric.mac.platformtest` (PN 0.3): assembled
/// and signed by `scripts/bundle.sh --suite platform`, with the probe as `Contents/MacOS/Fabric`, and driven
/// through LaunchServices, `SMAppService` (from the probe's UI role) and the probe's command channel.
///
/// The bundle is built with its own SwiftPM folder (`build/platform-swiftpm`), because the outer `swift test`
/// holds the lock of the default one. Every check ends with `tearDown()`, which unregisters the job, quits the
/// probes and deletes the probe's Keychain items, so a failing check leaves nothing registered.
struct ScratchBundle {
    /// The scratch bundle identifier.
    static let identifier = "app.fabric.mac.platformtest"

    /// The bundle folder.
    let app: URL
    /// The folder the probes record into (beside the bundle, see the probe's `ProbeRecorder`).
    let results: URL

    /// The executable inside the bundle.
    var executable: URL { app.appending(path: "Contents/MacOS/Fabric") }

    /// Assembles a fresh bundle in this run's folder and clears earlier records.
    static func assemble() throws(PlatformCheckError) -> ScratchBundle {
        let folder = Repository.runDirectory.appending(path: "platform", directoryHint: .isDirectory)
        let bundle = ScratchBundle(
            app: folder.appending(path: "FabricPlatformTest.app", directoryHint: .isDirectory),
            results: folder.appending(path: "FabricPlatformTest.results", directoryHint: .isDirectory))
        try? FileManager.default.removeItem(at: bundle.results)
        try bundle.rebuild()
        return bundle
    }

    /// Assembles the bundle again in place: a new `FabricBuildID`, a new signature, the same path (an in-place
    /// update, PN-P2).
    func rebuild() throws(PlatformCheckError) {
        let outcome = try Processes.script(
            "bundle.sh",
            [
                "--suite", "platform", "--output", app.deletingLastPathComponent().path(), "--scratch-path",
                Repository.root.appending(path: "build/platform-swiftpm").path(),
            ])
        guard outcome.status == 0 else {
            throw .processFailed("bundle.sh --suite platform: \(outcome.standardError)")
        }
    }

    /// The `FabricBuildID` of the bundle on disk.
    func buildID() throws(PlatformCheckError) -> String {
        try Repository.plistString("FabricBuildID", in: app.appending(path: "Contents/Info.plist"))
    }

    /// Starts a UI-role instance through LaunchServices (`open -n`), as Finder or the Dock would.
    func openInterface() throws(PlatformCheckError) {
        try Processes.tool("/usr/bin/open", ["-n", app.path()])
    }

    /// Runs a one-shot probe through LaunchServices and waits for it to exit (`open -n -W … --args`).
    func runThroughLaunchServices(_ probe: String) throws(PlatformCheckError) {
        try Processes.tool("/usr/bin/open", ["-n", "-W", app.path(), "--args", "--platform-probe=\(probe)"])
    }

    /// Runs a one-shot probe directly from this (shell-launched) test process.
    func runFromShell(_ probe: String) throws(PlatformCheckError) -> ProcessOutcome {
        try Processes.run(executable, arguments: ["--platform-probe=\(probe)"])
    }

    /// Posts one command to the probe processes of `role` and returns its token.
    func send(_ command: String, to role: ProbeRole, argument: String? = nil) -> String {
        let token = UUID().uuidString
        let fields: [String: String?] = ["token": token, "target": role.rawValue, "command": command, "argument": argument]
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name("\(Self.identifier).probe.command"), object: nil,
            userInfo: fields.compactMapValues { $0 }, deliverImmediately: true)
        return token
    }

    /// Sends a command and waits for its result record.
    func perform(
        _ command: String, on role: ProbeRole, argument: String? = nil, timeout: Duration = .seconds(10)
    ) async throws(PlatformCheckError) -> ProbeRecord {
        let token = send(command, to: role, argument: argument)
        return try await awaitRecord("\(command) on \(role)", timeout: timeout) {
            $0.token == token && $0.kind == .commandResult
        }
    }

    /// Waits for the launch record of a new process of `role` whose pid is not in `earlier`.
    func awaitLaunch(
        of role: ProbeRole, excluding earlier: Set<Int32> = [], timeout: Duration = .seconds(20)
    ) async throws(PlatformCheckError) -> ProbeRecord {
        try await awaitRecord("launch of \(role)", timeout: timeout) {
            $0.kind == .launched && $0.role == role && !earlier.contains($0.pid)
        }
    }

    /// Polls the results folder until a record matches, or throws `timedOut` naming `what`.
    func awaitRecord(
        _ what: String, timeout: Duration, matching predicate: (ProbeRecord) -> Bool
    ) async throws(PlatformCheckError) -> ProbeRecord {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if let match = try records().first(where: predicate) {
                return match
            }
            try? await Task.sleep(for: .milliseconds(200))
        }
        throw .timedOut(what)
    }

    /// Whether a record matching `predicate` appears within `timeout`; used where either answer is a recorded
    /// outcome rather than a failure (W0-7, W0-9).
    func recordAppears(within timeout: Duration, matching predicate: (ProbeRecord) -> Bool) async throws(PlatformCheckError) -> Bool {
        do {
            _ = try await awaitRecord("an optional record", timeout: timeout, matching: predicate)
            return true
        } catch .timedOut {
            return false
        }
    }

    /// Every record written so far, oldest first (file names start with the system uptime in nanoseconds).
    func records() throws(PlatformCheckError) -> [ProbeRecord] {
        guard FileManager.default.fileExists(atPath: results.path()) else {
            return []
        }
        do {
            let names = try FileManager.default.contentsOfDirectory(atPath: results.path())
                .filter { $0.hasSuffix(".json") }
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            return try names.map {
                try JSONDecoder().decode(ProbeRecord.self, from: Data(contentsOf: results.appending(path: $0)))
            }
        } catch {
            throw .fileFailed("cannot read the probe records: \(error)")
        }
    }

    /// Opens the UI role and registers the agent job from it, then waits for the headless role to launch.
    func startBothRoles() async throws(PlatformCheckError) -> RunningRoles {
        try openInterface()
        let interface = try await awaitLaunch(of: .app)
        let registration = try await perform("register", on: .app)
        guard registration.values["outcome"] == "registered" else {
            throw .processFailed("register() failed: \(registration.values)")
        }
        let agent = try await awaitLaunch(of: .agent, timeout: .seconds(30))
        return RunningRoles(interface: interface, agent: agent)
    }

    /// Quits the UI role and the headless role, unregisters, reassembles in place and starts both again
    /// (re-registration, which PN-D2 does at every build change).
    func rebuildAndRestart(after roles: RunningRoles) async throws(PlatformCheckError) -> RunningRoles {
        _ = try await perform("unregister", on: .app, timeout: .seconds(20))
        _ = try await perform("quit", on: .app)
        try rebuild()
        try openInterface()
        let interface = try await awaitLaunch(of: .app, excluding: [roles.interface.pid])
        _ = try await perform("register", on: .app)
        let agent = try await awaitLaunch(of: .agent, excluding: [roles.agent.pid], timeout: .seconds(30))
        return RunningRoles(interface: interface, agent: agent)
    }

    /// Best-effort cleanup after every check: unregister through a running UI role or, failing that, boot the job
    /// out with `launchctl`; quit the probes; delete the Keychain items through LaunchServices.
    func tearDown() {
        let interfaceAlive = ((try? records()) ?? []).contains { $0.kind == .launched && $0.role == .app && Processes.isAlive($0.pid) }
        if interfaceAlive {
            _ = send("unregister", to: .app)
            Thread.sleep(forTimeInterval: 3)
            _ = send("quit", to: .app)
        }
        _ = try? Processes.run(
            URL(filePath: "/bin/launchctl"), arguments: ["bootout", "gui/\(getuid())/\(Self.identifier).agent"])
        _ = send("quit", to: .agent)
        try? runThroughLaunchServices("keychain-cleanup")
    }
}

/// The launch records of a UI role and a headless role that run at the same time.
struct RunningRoles {
    /// The UI role's launch record.
    let interface: ProbeRecord
    /// The headless role's launch record.
    let agent: ProbeRecord
}

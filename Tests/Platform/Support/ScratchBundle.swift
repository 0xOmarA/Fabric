import FabricCore
import Foundation

/// The platform suite's bundle under PN's scratch identifier `app.fabric.mac.platformtest` (PN 0.3): assembled and
/// signed by `scripts/bundle.sh --suite platform`, with the probe as `Contents/MacOS/Fabric`, and driven through
/// LaunchServices, `SMAppService` (from the probe's UI role), the probe's command channel and, for the interface steps,
/// `FabricTestDriver`.
///
/// The bundle is built with its own SwiftPM folder (`build/platform-swiftpm`), because the outer `swift test` holds the
/// lock of the default one. Every check ends with `tearDown()`, which removes the bundle's delivered notifications,
/// unregisters the job, quits the probes, deletes the probe's Keychain items, and unregisters the bundle from
/// LaunchServices and deletes it, so a failing check leaves nothing registered and no later open by identifier,
/// notification click or login item can start a stale copy (`scripts/test.sh` sweeps what a teardown missed at the end
/// of the run, and the copies earlier runs left at its start). Notification identifiers carry a tag unique to this
/// assembly (`notification(_:)`), and `startBothRoles` removes every delivered notification first, so no check can find
/// or click a notification an earlier run left. PN-M8 needs a notification permission that was never decided; macOS
/// offers no way to forget one, so that check assembles the same probe once per machine under its own identifier
/// (`ScratchIdentity.permission`).
struct ScratchBundle {
    /// The scratch bundle identifier of the standard bundle.
    static let identifier = "app.fabric.mac.platformtest"

    /// The identity the bundle was assembled under.
    let identity: ScratchIdentity
    /// The code that performs the probe roles' platform calls.
    let backend: ProbeBackend
    /// The bundle folder.
    let app: URL
    /// The folder the probes record into (beside the bundle, see the probe's `ProbeRecorder`).
    let results: URL
    /// A tag unique to this assembly, appended to every notification identifier.
    let runTag: String

    /// The executable inside the bundle.
    var executable: URL { app.appending(path: "Contents/MacOS/Fabric") }

    /// What `FabricTestDriver` watches for this bundle.
    var presenceTarget: PresenceTarget {
        PresenceTarget(bundleIdentifier: identity.bundleIdentifier, bundlePath: app.path(percentEncoded: false))
    }

    /// The bundle as System Settings > Notifications lists it.
    var appReference: AppReference {
        AppReference(name: identity.displayName, bundleIdentifier: identity.bundleIdentifier)
    }

    /// The notification identifier `name` made unique to this assembly, so neither a banner nor a delivered entry of an
    /// earlier run carries it. It is in Fabric's `fab1.` format, because the production presenter lists only Fabric's
    /// notifications; the direct calls take any identifier, so both backends post the same ones.
    func notification(_ name: String) -> String {
        "fab1.probe.\(name)-\(runTag)"
    }

    /// The text that finds a probe notification with this identifier on screen.
    func match(_ notification: String) -> NotificationMatch {
        NotificationMatch(appName: identity.displayName, text: notification)
    }

    /// Assembles a fresh bundle in this run's folder, clears earlier records and names `backend` for its roles.
    static func assemble(
        _ identity: ScratchIdentity = .standard, backend: ProbeBackend = .platformCalls
    ) throws(PlatformCheckError) -> ScratchBundle {
        let folder = try Repository.runFolder(named: "platform")
        let bundle = ScratchBundle(
            identity: identity, backend: backend,
            app: folder.appending(path: "\(identity.bundleName).app", directoryHint: .isDirectory),
            results: folder.appending(path: "\(identity.bundleName).results", directoryHint: .isDirectory),
            runTag: String(UUID().uuidString.prefix(8)).lowercased())
        try? FileManager.default.removeItem(at: bundle.results)
        try bundle.nameBackend()
        try bundle.rebuild()
        return bundle
    }

    /// Writes `backend` to the results folder, where every role reads it at launch (the probe's `ProbeBackend.read`),
    /// and the run's window-screen request beside it when it is set (`WindowScreenRequest.fileName`): launchd starts
    /// the headless role from the job `SMAppService` registered, with none of the run's environment, so the probe
    /// reads the request from the file and passes it on to the UI roles the headless role launches (`ProbeWindowScreen`).
    private func nameBackend() throws(PlatformCheckError) {
        do {
            try FileManager.default.createDirectory(at: results, withIntermediateDirectories: true)
            try Data(backend.rawValue.utf8).write(to: results.appending(path: ProbeBackend.fileName), options: .atomic)
            if let request = WindowScreenRequest.forwarded()[WindowScreenRequest.variable] {
                try Data(request.utf8).write(to: results.appending(path: WindowScreenRequest.fileName), options: .atomic)
            }
        } catch {
            throw .fileFailed("cannot name the probe backend: \(error)")
        }
    }

    /// Assembles the bundle again in place: a new `FabricBuildID`, a new signature, the same path (an in-place
    /// update, PN-P2).
    func rebuild() throws(PlatformCheckError) {
        let outcome = try Processes.script(
            "bundle.sh",
            [
                "--suite", "platform", "--output", app.deletingLastPathComponent().path(), "--scratch-path",
                Repository.root.appending(path: "build/platform-swiftpm").path(), "--identity-plist",
                try identity.identityPlist().path(),
            ])
        guard outcome.status == 0 else {
            throw .processFailed("bundle.sh --suite platform: \(outcome.standardError)")
        }
    }

    /// The `FabricBuildID` of the bundle on disk.
    func buildID() throws(PlatformCheckError) -> String {
        try Repository.plistString("FabricBuildID", in: app.appending(path: "Contents/Info.plist"))
    }

    /// Starts a UI-role instance through LaunchServices (`open -g -n`), passing on the run's window-screen request.
    /// LaunchServices does not activate it (`-g`); the role activates itself only while the run does not ask for the
    /// built-in display (`ProbeFocus`), so it never takes the person's focus then.
    func openInterface() throws(PlatformCheckError) {
        try Processes.tool("/usr/bin/open", ["-g", "-n"] + WindowScreenRequest.openArguments() + [app.path()])
    }

    /// Runs a one-shot probe through LaunchServices (`open -g -n … --args`, never activated) and waits up to 20 s for
    /// its record, whose parent is launchd. `open -W` is not used: the probe exits within milliseconds, often before
    /// `open` starts watching it, and `open` then fails with "Unable to block on applications".
    @discardableResult
    func runThroughLaunchServices(_ probe: String) throws(PlatformCheckError) -> ProbeRecord {
        let earlier = Set(try records().filter { $0.kind == .oneShotResult }.map(\.pid))
        try Processes.tool(
            "/usr/bin/open", ["-g", "-n"] + WindowScreenRequest.openArguments() + [app.path(), "--args", "--platform-probe=\(probe)"])
        let deadline = ContinuousClock.now + .seconds(20)
        while ContinuousClock.now < deadline {
            let record = try records().first { record in
                record.kind == .oneShotResult && record.values["probe"] == probe && record.values["ppid"] == "1"
                    && !earlier.contains(record.pid)
            }
            if let record {
                return record
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
        throw .timedOut("the one-shot \(probe) started through LaunchServices")
    }

    /// Runs a one-shot probe directly from this (shell-launched) test process; a probe still running after 20 s
    /// (blocked on a Keychain dialog) is terminated and reported as `timedOut`.
    func runFromShell(_ probe: String) throws(PlatformCheckError) -> ProcessOutcome {
        try Processes.run(executable, arguments: ["--platform-probe=\(probe)"], timeout: .seconds(20))
    }

    /// Posts one command to the probe processes of `role` and returns its token.
    func send(_ command: String, to role: ProbeRole, argument: String? = nil) -> String {
        let token = UUID().uuidString
        let fields: [String: String?] = ["token": token, "target": role.rawValue, "command": command, "argument": argument]
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name("\(identity.bundleIdentifier).probe.command"), object: nil,
            userInfo: fields.compactMapValues { $0 }, deliverImmediately: true)
        return token
    }

    /// Sends a command and waits for its result record.
    func perform(
        _ command: String, on role: ProbeRole, argument: String? = nil, timeout: Duration = .seconds(10)
    ) async throws(PlatformCheckError) -> ProbeRecord {
        let token = send(command, to: role, argument: argument)
        return try await awaitResult(of: token, "\(command) on \(role)", timeout: timeout)
    }

    /// Waits for the result record of the command sent with `token`.
    func awaitResult(of token: String, _ what: String, timeout: Duration) async throws(PlatformCheckError) -> ProbeRecord {
        try await awaitRecord(what, timeout: timeout) { $0.token == token && $0.kind == .commandResult }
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

    /// The record matching `predicate` if one appears within `timeout`; used where its absence is a recorded
    /// outcome rather than a failure (PN-M1, PN-M2).
    func optionalRecord(within timeout: Duration, matching predicate: (ProbeRecord) -> Bool) async throws(PlatformCheckError) -> ProbeRecord? {
        do {
            return try await awaitRecord("an optional record", timeout: timeout, matching: predicate)
        } catch .timedOut {
            return nil
        }
    }

    /// Whether a record matching `predicate` appears within `timeout`; used where either answer is a recorded
    /// outcome rather than a failure (W0-7, W0-9).
    func recordAppears(within timeout: Duration, matching predicate: (ProbeRecord) -> Bool) async throws(PlatformCheckError) -> Bool {
        try await optionalRecord(within: timeout, matching: predicate) != nil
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

    /// Opens the UI role, removes every delivered notification of the bundle, makes sure notifications are authorised
    /// (unless `authorization` says to leave the permission undecided), registers the agent job from the UI role and
    /// waits for the headless role to launch.
    func startBothRoles(authorization: AuthorizationSetup = .ensureAuthorized) async throws(PlatformCheckError) -> RunningRoles {
        try openInterface()
        let interface = try await awaitLaunch(of: .app)
        _ = try await perform("removeAllDelivered", on: .app)
        switch authorization {
        case .ensureAuthorized: try await ensureNotificationsAuthorized()
        case .leaveUndecided: break
        }
        let registration = try await perform("register", on: .app)
        guard registration.values["outcome"] == "registered" else {
            throw .processFailed("register() failed: \(registration.values)")
        }
        let agent = try await awaitLaunch(of: .agent, timeout: .seconds(30))
        return RunningRoles(interface: interface, agent: agent)
    }

    /// Authorises notifications for the bundle without the owner: nothing when they already are; the UI role's
    /// request answered "Allow" by `FabricTestDriver` while undecided; "Allow notifications" switched on in System
    /// Settings (journaled, so `restoreAll` switches it off again) while denied. While the run asks for the built-in
    /// display, with one display or more (`UnplacedWindows.focusIsRuledOut`), neither is done: the permission prompt shows
    /// where macOS chooses, the main display, and answering it presses Allow, through the prompt's
    /// Options menu when that is how it offers it, which takes the person's keyboard; System Settings comes forward. So an
    /// undecided permission fails the check before the request is sent, naming `UnplacedWindows.skipReason` while
    /// another display is attached and `UnplacedWindows.focusSkipReason` with the built-in display alone, and a denied one fails at
    /// the driver's refusal (`SystemWindowGate`).
    ///
    /// The "Allow" answer is one of the suite's two permanent changes (PN 4.2, `Tests/Platform/ManualChecks.md`): macOS
    /// cannot forget a decided permission, so the first platform run on a Mac leaves `app.fabric.mac.platformtest`
    /// authorised with its System Settings > Notifications entry, and every later run finds it authorised. It is kept
    /// on purpose, because every check that posts needs it; PN-M8's identifier is the other permanent change.
    func ensureNotificationsAuthorized() async throws(PlatformCheckError) {
        let current = try await perform("authorization", on: .app).value("authorization")
        switch current {
        case "authorized":
            return
        case "notDetermined":
            if UnplacedWindows.focusIsRuledOut {
                let reason = await MainActor.run(body: { UnplacedWindows.areRuledOut }) ? UnplacedWindows.skipReason : UnplacedWindows.focusSkipReason
                throw .processFailed(
                    "\(reason): the notification permission of \(identity.bundleIdentifier) is undecided, and asking for it shows its prompt "
                        + "where macOS chooses and answering it takes the person's keyboard; run the suite once outside the queue to decide it")
            }
            let driver = try TestDriver.connect()
            let token = send("requestAuthorization", to: .app)
            _ = try driver.answerPermissionPrompt(appName: identity.displayName, answer: .allow, timeout: .seconds(20))
            let decision = try await awaitResult(of: token, "requestAuthorization on app", timeout: .seconds(20))
            guard decision.values["decision"] == "granted" else {
                throw .processFailed("notifications were not authorised: \(decision.values)")
            }
        default:
            _ = try TestDriver.connect().change(
                .setNotificationSetting(app: appReference, setting: .allowNotifications(.on)))
        }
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

    /// Best-effort cleanup after every check: remove the delivered notifications through whichever role still runs,
    /// unregister through a running UI role or, failing that, boot the job out with `launchctl`; quit the probes;
    /// delete the Keychain items through LaunchServices; then unregister the bundle from LaunchServices and delete it.
    func tearDown() {
        let alive = ((try? records()) ?? []).filter { $0.kind == .launched && Processes.isAlive($0.pid) }
        let interfaceAlive = alive.contains { $0.role == .app }
        [ProbeRole.app, .agent].filter { role in alive.contains { $0.role == role } }.forEach {
            _ = send("removeAllDelivered", to: $0)
        }
        Thread.sleep(forTimeInterval: alive.isEmpty ? 0 : 1)
        if interfaceAlive {
            _ = send("unregister", to: .app)
            Thread.sleep(forTimeInterval: 3)
            _ = send("quit", to: .app)
        }
        _ = try? Processes.run(
            URL(filePath: "/bin/launchctl"), arguments: ["bootout", "gui/\(getuid())/\(identity.bundleIdentifier).agent"])
        _ = send("quit", to: .agent)
        _ = try? runThroughLaunchServices("keychain-cleanup")
        removeFromLaunchServices()
    }

    /// Unregisters the bundle from LaunchServices and deletes it, keeping its results folder, for a check whose probe
    /// touched nothing else (the glass shell), so none of `tearDown()`'s steps for notifications, jobs and the Keychain
    /// is needed.
    func discard() {
        removeFromLaunchServices()
    }

    /// Unregisters the bundle from LaunchServices (`lsregister -u`) and deletes it, keeping its results folder. The
    /// tool's status is not checked: it is non-zero for a bundle LaunchServices never registered, and a deleted bundle
    /// has nothing left to launch.
    private func removeFromLaunchServices() {
        _ = try? Processes.run(Self.launchServicesRegister, arguments: ["-u", app.path(percentEncoded: false)])
        try? FileManager.default.removeItem(at: app)
    }

    /// LaunchServices' registration tool.
    static let launchServicesRegister = URL(
        filePath: "/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework"
            + "/Versions/A/Support/lsregister")
}

/// Whether `startBothRoles` makes sure notifications are authorised.
enum AuthorizationSetup {
    /// Authorise them (through the driver if needed), as every check but PN-M8 needs.
    case ensureAuthorized
    /// Leave the permission as it is, so PN-M8 can observe `.notDetermined`, and so the agent-access legs, which post
    /// no notification, never depend on System Settings (AA 0.4).
    case leaveUndecided
}

/// The identifier and names a scratch bundle is assembled under.
struct ScratchIdentity: Equatable {
    /// `CFBundleIdentifier`.
    let bundleIdentifier: String
    /// `CFBundleDisplayName`, which Notification Center, Login Items and the permission prompt show.
    let displayName: String
    /// `CFBundleName`, which names the bundle folder and its results folder.
    let bundleName: String

    /// PN's scratch identity, as `Packaging/Identity.plist` names it.
    static let standard = ScratchIdentity(
        bundleIdentifier: ScratchBundle.identifier, displayName: "Fabric Platform Test", bundleName: "FabricPlatformTest")

    /// PN-M8's one fixed identifier, whose notification permission is `.notDetermined` until PN-M8 first runs on a
    /// machine. PN-M8 runs only while its once-per-machine record (`PermissionCheckRecord`) is absent, so this is the
    /// only identifier that can ever leave a permanent entry in System Settings > Notifications, and PN-M8 tries to
    /// remove even that one through the driver.
    ///
    /// The identifier is `.permission2`: the first version of PN-M8 waited for the headless role's request as if it
    /// had to answer, failed while it was still pending, and so left `.permission` decided (`denied`) on the owner's
    /// Mac without recording an answer (PN F-PN20).
    static let permission = ScratchIdentity(
        bundleIdentifier: "\(ScratchBundle.identifier).permission2", displayName: "Fabric Platform Permission",
        bundleName: "FabricPlatformPermission")

    /// The `Identity.plist` that `bundle.sh` reads: the checked-in file for the standard identity, otherwise a
    /// file with the checked-in signing identity and version whose only `Bundles` entry, `platform`, names this
    /// identity.
    func identityPlist() throws(PlatformCheckError) -> URL {
        guard self != .standard else {
            return Repository.identityPlist
        }
        let shared = try ["SigningIdentity", "ShortVersion", "BuildNumber"].map { key throws(PlatformCheckError) in
            (key, try Repository.plistString(key, in: Repository.identityPlist))
        }
        let platform = ["BundleIdentifier": bundleIdentifier, "DisplayName": displayName, "BundleName": bundleName]
        let root: [String: Any] = Dictionary(uniqueKeysWithValues: shared).merging(["Bundles": ["platform": platform]]) {
            current, _ in current
        }
        let url = try Repository.scratchFolder(named: "identity-plist").appending(path: "Identity.plist")
        do {
            try PropertyListSerialization.data(fromPropertyList: root, format: .xml, options: 0).write(to: url)
        } catch {
            throw .fileFailed("cannot write a fresh Identity.plist: \(error)")
        }
        return url
    }
}

/// The launch records of a UI role and a headless role that run at the same time.
struct RunningRoles {
    /// The UI role's launch record.
    let interface: ProbeRecord
    /// The headless role's launch record.
    let agent: ProbeRecord
}

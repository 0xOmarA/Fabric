package import FabricCore
package import Foundation
internal import FabricRuntime
internal import FabricStore
internal import os

/// Connects the app and its launchd role to the same installation and update journal.
package struct UpdateSession: Sendable {
    private static let coordinatorArgument = "--fabric-update-coordinate"
    private static let probeArgument = "--fabric-update-probe"
    #if DEBUG
    private static let rootVariable = "FABRIC_UPDATE_REHEARSAL_ROOT"
    private static let modeVariable = "FABRIC_UPDATE_REHEARSAL_MODE"
    private static let feedVariable = "FABRIC_UPDATE_REHEARSAL_FEED"
    #endif

    package enum Mode: String, Sendable {
        case role
        case coordinate
        case probe
        case pairWorker
        case preferences
    }

    package let mode: Mode
    private let root: URL
    private let data: URL
    private let bundleID: String
    private let stamp: String
    private let environment: [String: String]
    private let time: TimeSource
    private let installation: UpdateInstallation
    private let validator: SignedUpdateBundle?
    private let version: UpdateVersion
    private let fixture: Bool
    private let feed: URL?
    private let reader: BundleBuildReader

    package var canSchedule: Bool { !fixture || feed != nil }

    package static func read(
        bundle: Bundle = .main, data: URL, environment: [String: String] = ProcessInfo.processInfo.environment,
        arguments: [String] = CommandLine.arguments, time: TimeSource
    ) throws -> Self? {
        #if DEBUG
        if BuildIdentity.channel == .tests, let path = environment[rootVariable] {
            return try rehearsal(bundle: bundle, data: data, environment: environment, path: path, time: time)
        }
        #endif
        let mode: Mode = arguments.contains(coordinatorArgument) ? .coordinate : arguments.contains(probeArgument) ? .probe : .role
        guard BuildIdentity.channel == .release, bundle.bundleIdentifier == Channel.release.bundleIdentifier else {
            if mode != .role { throw UpdateProblem.protectedLocation }
            return nil
        }
        let target = bundle.bundleURL.standardizedFileURL
        let parent = target.deletingLastPathComponent()
        let homeApplications = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Applications").path
        guard target.lastPathComponent == "Fabric.app", parent.path == "/Applications" || parent.path == homeApplications else {
            if mode != .role { throw UpdateProblem.moveToApplications }
            return nil
        }
        let installed = try UpdateNode(directory: target)
        guard installed.owner == geteuid(), FileManager.default.isWritableFile(atPath: parent.path) else {
            if mode != .role { throw UpdateProblem.protectedLocation }
            return nil
        }
        let reader = BundleBuildReader(bundle: bundle)
        let stamp = try launchStamp(bundle, reader: reader)
        do {
            let store = try UpdateDeviceStore(root: data.appending(path: "Software Updates"))
            let installation = try UpdateInstallation(target: target, allowedParent: parent)
            return Self(mode: mode, root: store.root, data: data, bundleID: Channel.release.bundleIdentifier, stamp: stamp,
                        environment: environment, time: time, installation: installation,
                        validator: try? SignedUpdateBundle(bundleID: Channel.release.bundleIdentifier), version: try launchVersion(bundle),
                        fixture: false, feed: nil, reader: reader)
        } catch {
            let journal = parent.appending(path: ".Fabric.Update/transaction.json")
            if mode == .role, !FileManager.default.fileExists(atPath: journal.path) { return nil }
            throw error
        }
    }

    /// A rehearsal requires a test-suite bundle at the exact canonical path in a fresh temporary workspace.
    #if DEBUG
    private static func rehearsal(bundle: Bundle, data: URL, environment: [String: String], path: String, time: TimeSource) throws -> Self {
        let root = URL(filePath: path, directoryHint: .isDirectory).standardizedFileURL
        let prefix = "fabric-updates-rehearsal-"
        let temporary = URL(filePath: "/private/tmp", directoryHint: .isDirectory).standardizedFileURL
        guard path == "/private/tmp/" + root.lastPathComponent, root.deletingLastPathComponent().path == temporary.path,
              root.lastPathComponent.hasPrefix(prefix),
              let run = UUID(uuidString: String(root.lastPathComponent.dropFirst(prefix.count))),
              run.uuidString.lowercased() == root.lastPathComponent.dropFirst(prefix.count),
              root.resolvingSymlinksInPath().path == root.path,
              bundle.object(forInfoDictionaryKey: "FabricTestSuite") as? String == "gui" else {
            throw UpdateProblem.protectedLocation
        }
        let target = root.appending(path: "Fabric.app", directoryHint: .isDirectory)
        let bundleID = "app.fabric.mac.updates.\(run.uuidString.lowercased())"
        guard bundle.bundleURL.standardizedFileURL.path == target.path, bundle.bundleIdentifier == bundleID,
              environment[AgentJobChoice.variable] == bundleID + ".agent",
              data.path == path + "/Data", environment[SuiteIsolation.dataRootVariable] == data.path,
              environment[SuiteIsolation.keychainRunVariable] == run.uuidString.lowercased() else {
            throw UpdateProblem.protectedLocation
        }
        _ = try SuiteIsolation.check(environment: environment)
        try UpdateFiles.makePrivateDirectory(root)
        try UpdateFiles.makePrivateDirectory(data)
        let validator = try SignedUpdateBundle(bundleID: bundleID, suite: "gui")
        let reader = BundleBuildReader(bundle: bundle)
        let rawStamp = try launchStamp(bundle, reader: reader)
        let mode = try environment[modeVariable].map {
            guard let mode = Mode(rawValue: $0) else { throw UpdateProblem.protectedLocation }
            return mode
        } ?? .role
        let feed = try environment[feedVariable].map { value in
            guard let url = URL(string: value), url.scheme == "http", url.host == "127.0.0.1", let port = url.port,
                  (1...65_535).contains(port), url.path.isEmpty, url.user == nil, url.password == nil,
                  url.query == nil, url.fragment == nil else { throw UpdateProblem.protectedLocation }
            return url
        }
        let installation = try UpdateInstallation(target: target, allowedParent: root, mayCoordinate: true)
        return Self(mode: mode, root: root, data: data, bundleID: bundleID, stamp: rawStamp,
                    environment: environment, time: time, installation: installation, validator: validator, version: try launchVersion(bundle),
                    fixture: true, feed: feed, reader: reader)
    }
    #endif

    private static func launchStamp(_ bundle: Bundle, reader: BundleBuildReader) throws -> String {
        guard let stamp = bundle.object(forInfoDictionaryKey: BundleBuildReader.key) as? String,
              try BundleBuildReader.stamp(of: stamp) == reader.runningBuild() else { throw UpdateProblem.couldNotVerify }
        return stamp
    }

    private static func launchVersion(_ bundle: Bundle) throws -> UpdateVersion {
        guard let text = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let version = UpdateVersion(text) else { throw UpdateProblem.couldNotVerify }
        return version
    }

    /// Holds the shared gate until the role's process has really stopped. A worker blocked by maintenance holds no lock.
    package struct Lease: Sendable {
        private let lock: UpdateFileLock
        fileprivate init(_ lock: UpdateFileLock) { self.lock = lock }
    }

    package func awaitAdmission(_ role: UpdateRole) async throws -> Lease? {
        let watch = try UpdateGateChanges(installation.control)
        defer { withExtendedLifetime(watch) {} }
        var changes = watch.events.makeAsyncIterator()
        var attemptedRecovery: UUID?
        var observedCoordinator: Int32?
        var ownerWatch: UpdateGateChanges.ExitWatch?
        defer { ownerWatch?.cancel() }
        let launch = try BundleBuildReader.stamp(of: stamp)
        while !Task.isCancelled {
            switch try installation.roleAdmission(stamp: stamp, diskMatches: { (try? reader.diskBuild()) == launch }) {
            case .running(let lock):
                if let journal = try installation.journal(), journal.phase == .dataMayOpen, try orphanedInstallation() {
                    try? startRecovery(transaction: journal.id)
                }
                return Lease(lock)
            case .replaced: return nil
            case .parked:
                try writePresence(role, ready: false, parked: true, activity: nil)
                if fixture {
                    try? UpdateFiles.write(stamp, to: root.appending(path: role == .app ? "app-parked.json" : "worker-parked.json"))
                }
                let journal = try installation.journal()
                let coordinator = journal?.coordinatorPID
                if coordinator != observedCoordinator {
                    ownerWatch?.cancel()
                    observedCoordinator = coordinator
                    ownerWatch = coordinator.flatMap { $0 > 0 ? watch.watchExit(of: $0) : nil }
                }
                if let journal, journal.phase != .repair, journal.id != attemptedRecovery,
                   try orphanedInstallation() {
                    attemptedRecovery = journal.id
                    try startRecovery(transaction: journal.id)
                }
                guard await changes.next() != nil else { return nil }
            }
        }
        return nil
    }

    private func orphanedInstallation() throws -> Bool {
        // The process watcher is only a wakeup. An actually held kernel lock always wins.
        let lease = try installation.coordinate()
        return lease != nil
    }

    private func startRecovery(transaction: UUID) throws {
        let process = try startCoordinator()
        if fixture {
            try UpdateFiles.write(RehearsalRecovery(transaction: transaction, process: process),
                                  to: root.appending(path: "recovery-started.json"))
        }
    }

    private func startCoordinator() throws -> Int32 {
        // The scheduled role holds check.lock until the handoff. Recovery has its own lock in UpdateExchange.
        guard let validator else { throw UpdateProblem.couldNotVerify }
        let disk = try validator.validate(installation.target)
        if disk.stamp != stamp {
            guard let journal = try installation.journal(), disk == journal.new || disk == journal.old else {
                throw UpdateProblem.couldNotVerify
            }
        }
        let (arguments, setup) = invocation(.coordinate)
        return try UpdateProcess.start(program, arguments, environment: setup).processIdentifier
    }

    private var program: URL { installation.target.appending(path: "Contents/MacOS/Fabric") }

    private func invocation(_ mode: Mode) -> ([String], [String: String]) {
        #if DEBUG
        if fixture {
            return ([LaunchRole.agentArgument], environment.merging([Self.modeVariable: mode.rawValue]) { _, mode in mode })
        }
        #endif
        return ([LaunchRole.agentArgument, mode == .probe ? Self.probeArgument : Self.coordinatorArgument], environment)
    }

    package struct AppActivity: Sendable, Codable, Equatable {
        let window: UpdateWindowIntent
        let canCheckpoint: Bool
        let callActive: Bool

        package init(window: UpdateWindowIntent, canCheckpoint: Bool, callActive: Bool) {
            self.window = window
            self.canCheckpoint = canCheckpoint
            self.callActive = callActive
        }
    }

    /// A role reports readiness after its normal startup milestone. Only changes to the app's readiness or window
    /// disposition are written, so an idle process does not repeatedly flush the filesystem.
    package func observe(_ role: UpdateRole, activity: @Sendable () async -> AppActivity? = { nil },
                         onDrain: @Sendable (UUID) async -> Bool) async {
        do {
            let clock = OpenedClock.continuous(of: time)
            var last = await activity()
            var quietSince = workerQuietSince(role, previous: nil)
            try writePresence(role, ready: true, activity: last, quietSince: quietSince)
            var lastDrain: UUID?
            while !Task.isCancelled {
                if let journal = try installation.journal(), journal.phase == .draining, journal.old.stamp == stamp,
                   lastDrain != journal.id {
                    lastDrain = journal.id
                    if await onDrain(journal.id) { return }
                }
                try await clock.sleep(for: .milliseconds(500))
                let current = await activity()
                let quiet = workerQuietSince(role, previous: quietSince)
                if current != last || quiet != quietSince {
                    try writePresence(role, ready: true, activity: current, quietSince: quiet)
                    last = current
                    quietSince = quiet
                }
            }
        } catch {
            if !Task.isCancelled { Log.platform.error("software update readiness check failed: \(cases: error)") }
        }
    }

    private func workerQuietSince(_ role: UpdateRole, previous: TimeInterval?) -> TimeInterval? {
        guard role == .worker, active(.app) == nil else { return nil }
        return previous ?? updateClock.uptime()
    }

    package func acknowledge(_ role: UpdateRole, transaction: UUID) {
        guard let journal = try? installation.journal(), journal.id == transaction, journal.phase == .draining,
              journal.old.stamp == stamp else { return }
        try? UpdateFiles.write(UpdateAcknowledgement(transaction: transaction, process: getpid(), stamp: stamp), to: ackFile(role))
    }

    /// Fixtures load their job from the runner, outside the GUI’s process coalition.
    /// Record that pairing through Fabric’s ordinary device preference store.
    package func pairWorker() async throws {
        guard fixture, mode == .pairWorker, try installation.journal() == nil else { throw UpdateProblem.protectedLocation }
        let paths = FabricPaths(root: data)
        let signals = DistributedProcessSignals(namespace: DistributedProcessSignals.namespace(root: data))
        let preferences = try await DevicePreferences.open(paths, profile: .app, signals: signals)
        let running = try BundleBuildReader.stamp(of: stamp)
        try await preferences.writeStamp(RegistrationStamp(build: running, path: BundlePath(installation.target)))
        try await preferences.setBackgroundDelivery(.on)
    }

    package func configurePreferences() async throws {
        guard fixture, mode == .preferences else { throw UpdateProblem.protectedLocation }
        let configuration = try UpdateFiles.read(root.appending(path: "change-preferences.json"), as: RehearsalPreferences.self, limit: 256)
        guard let configuration else { throw UpdateProblem.protectedLocation }
        let installed = version
        let store = try UpdateDeviceStore(root: data.appending(path: "Software Updates"))
        let updater = UpdateCoordinator(store: store, lookup: RehearsalReleaseSource(root: root, time: time),
                                       installed: installed, architecture: .hardware, clock: .system(time),
                                       canonical: installation.target, mayCheck: true, sameRunningBuild: { true })
        if let checks = configuration.checks { try await updater.setChecks(checks) }
        if let installs = configuration.installs { try await updater.setInstalls(installs) }
    }

    package func probe() throws {
        guard mode == .probe, let validator, try validator.validate(installation.target).stamp == stamp,
              let journal = try installation.journal(), journal.new.stamp == stamp,
              journal.phase == .exchanged || journal.phase == .prepared else { throw UpdateProblem.couldNotVerify }
        try UpdateFiles.write(stamp, to: root.appending(path: "probe.json"))
    }

    package func coordinator() throws -> UpdateCoordinator {
        try makeCoordinator(deliverInThisProcess: false).0
    }

    /// The coordinator is a short-lived process separate from both roles it drains and restarts.
    package func coordinate() async throws {
        guard mode == .coordinate else { throw UpdateProblem.protectedLocation }
        let (coordinator, engine) = try makeCoordinator(deliverInThisProcess: true)
        if let journal = try installation.journal(), journal.phase != .finished, journal.phase != .aborted {
            try await engine.recover()
            try recordCompletion()
            return
        }
        if canSchedule {
            await coordinator.finishHandoff()
            try recordCompletion()
            return
        }
        while !Task.isCancelled {
            await coordinator.tick(role: .worker)
            if try recordCompletion() { return }
            try await engine.clock.sleep(.milliseconds(250))
        }
    }

    private func makeCoordinator(deliverInThisProcess: Bool) throws -> (UpdateCoordinator, UpdateExchange) {
        guard let validator else { throw UpdateProblem.couldNotVerify }
        let clock = updateClock
        let store = try UpdateDeviceStore(root: data.appending(path: "Software Updates"))
        let source: any UpdateLookingUp
        let fetcher: any UpdateFetching
        if let feed {
            source = GitHubUpdateSource(now: clock.wall, latestURL: feed.appending(path: "repos/0xOmarA/Fabric/releases/latest"),
                                        releases: feed.appending(path: "releases"))
            fetcher = UpdateDownload(clock: clock)
        } else if fixture {
            source = RehearsalReleaseSource(root: root, time: time)
            fetcher = RehearsalImageSource(root: root)
        } else {
            source = GitHubUpdateSource(now: clock.wall)
            fetcher = UpdateDownload(clock: clock)
        }
        let staging = UpdateStaging(installation: installation, images: UpdateDiskImages(), validator: validator)
        let runtime = InstalledUpdateRuntime(session: self, clock: clock)
        let engine = UpdateExchange(installation: installation, validator: validator, runtime: runtime, probe: { _, build in
            try await runProbe(expected: build.stamp)
        }, clock: clock)
        let handoff: (@Sendable () throws -> Void)?
        if deliverInThisProcess { handoff = nil } else { handoff = { _ = try startCoordinator() } }
        let delivery = UpdateDelivery(store: store, source: source, staging: staging, exchange: engine, fetcher: fetcher,
                                      installed: version, architecture: .hardware, clock: clock, unmetered: { true }, handoff: handoff)
        let launch = try BundleBuildReader.stamp(of: stamp)
        let coordinator = UpdateCoordinator(store: store, lookup: source, installed: version, architecture: .hardware,
                                            clock: clock, canonical: installation.target, mayCheck: canSchedule || deliverInThisProcess,
                                            managed: !fixture && Self.managed, delivery: delivery, tickInterval: fixture ? .seconds(1) : .seconds(10),
                                            sameRunningBuild: { (try? reader.diskBuild()) == launch })
        return (coordinator, engine)
    }

    static var managed: Bool {
        UserDefaults.standard.objectIsForced(forKey: "DisableSoftwareUpdates") &&
            UserDefaults.standard.bool(forKey: "DisableSoftwareUpdates")
    }

    private var updateClock: UpdateClock {
        let clock = UpdateClock.system(time)
        guard fixture else { return clock }
        return UpdateClock(wall: clock.wall, jitter: { _ in 0 }, uptime: clock.uptime, boot: clock.boot, sleep: clock.sleep)
    }

    @discardableResult
    private func recordCompletion() throws -> Bool {
        guard let journal = try installation.journal(), journal.phase == .finished else { return false }
        if fixture { try UpdateFiles.write(journal.new.stamp, to: root.appending(path: "completed.json")) }
        return true
    }

    private func runProbe(expected: String) async throws {
        #if DEBUG
        if fixture {
            let hold = root.appending(path: "hold-probe")
            let clock = OpenedClock.continuous(of: time)
            while FileManager.default.fileExists(atPath: hold.path) {
                try await clock.sleep(for: .milliseconds(100))
            }
        }
        #endif
        let (arguments, setup) = invocation(.probe)
        let receiptFile = root.appending(path: "probe.json")
        try? FileManager.default.removeItem(at: receiptFile)
        let status = try await UpdateProcess.run(program, arguments, environment: setup)
        let receipt = try UpdateFiles.read(receiptFile, as: String.self, limit: 256)
        guard status == 0, receipt == expected else { throw UpdateProblem.couldNotVerify }
    }

    fileprivate func active(_ role: UpdateRole) -> UpdatePresence? {
        guard let presence = try? UpdateFiles.read(presenceFile(role), as: UpdatePresence.self, limit: 4096),
              presence.isAlive else { return nil }
        return presence
    }

    fileprivate func checkedAck(_ role: UpdateRole, transaction: UUID, presence: UpdatePresence) -> UpdateDrainAck? {
        guard let ack = try? UpdateFiles.read(ackFile(role), as: UpdateAcknowledgement.self, limit: 4096),
              ack.transaction == transaction, ack.stamp == presence.stamp, ack.process == presence.process else { return nil }
        return UpdateDrainAck(transaction: transaction, role: role, stamp: ack.stamp, checkpointed: true)
    }

    private func writePresence(_ role: UpdateRole, ready: Bool, parked: Bool = false, activity: AppActivity?, quietSince: TimeInterval? = nil) throws {
        let pid = getpid()
        guard let start = ProcessKernel.record(of: pid) else { throw UpdateProblem.busy }
        try UpdateFiles.write(UpdatePresence(process: pid, startSeconds: start.startSeconds, startMicroseconds: start.startMicroseconds,
                                            stamp: stamp, ready: ready, parked: parked, activity: activity, quietSince: quietSince), to: presenceFile(role))
    }

    private func presenceFile(_ role: UpdateRole) -> URL { root.appending(path: role == .app ? "app.json" : "worker.json") }
    private func ackFile(_ role: UpdateRole) -> URL { root.appending(path: role == .app ? "app-drained.json" : "worker-drained.json") }

    fileprivate func resume(_ intent: UpdateResumeIntent, expecting stamp: String, clock: UpdateClock) async throws {
        let registration = ServiceManagementRegistration(bundleIdentifier: bundleID)
        if intent.workerWasAuthorized, let journal = try installation.journal(), journal.phase == .dataMayOpen,
           journal.new.stamp == stamp {
            let enabled = fixture ? true : await registration.status() == .enabled
            if enabled { try await advanceRegistration(journal) }
        }
        // Wake old workers parked at the gate after the helper drops its exclusive lock.
        try UpdateFiles.write(stamp, to: installation.control.appending(path: "resume-pulse.json"))
        if intent.window != .quit, active(.app)?.stamp != stamp || active(.app)?.parked == true {
            try await reopen(intent.window)
        }
        let deadline = clock.uptime() + 30
        while clock.uptime() < deadline {
            let gui = active(.app)
            let worker = active(.worker)
            let guiReady = intent.window == .quit || (gui?.stamp == stamp && gui?.ready == true)
            var workerReady = !intent.workerWasAuthorized || (worker?.stamp == stamp && worker?.ready == true)
            if !workerReady, !fixture { workerReady = await registration.status() != .enabled }
            if guiReady && workerReady { return }
            try await clock.sleep(.milliseconds(100))
        }
        throw UpdateProblem.needsRepair
    }

    private func advanceRegistration(_ journal: UpdateInstallJournal) async throws {
        let path = BundlePath(installation.target)
        let old = RegistrationStamp(build: try BundleBuildReader.stamp(of: journal.old.stamp), path: path)
        let new = RegistrationStamp(build: try BundleBuildReader.stamp(of: journal.new.stamp), path: path)
        let signals = DistributedProcessSignals(namespace: DistributedProcessSignals.namespace(root: fixture ? data : nil))
        let preferences = try await DevicePreferences.open(FabricPaths(root: data), profile: .app, signals: signals)
        try await preferences.advanceStamp(from: old, to: new)
    }

    private func reopen(_ window: UpdateWindowIntent) async throws {
        var arguments = ["-n"]
        if fixture || window != .visible { arguments.append("-j") }
        let (options, launchArguments, setup) = reopenProfile()
        arguments += options + [installation.target.path] + launchArguments
        guard try await UpdateProcess.run(URL(filePath: "/usr/bin/open"), ["-g"] + arguments, environment: setup) == 0 else {
            throw UpdateProblem.needsRepair
        }
    }

    private func reopenProfile() -> (options: [String], launchArguments: [String], environment: [String: String]) {
        #if DEBUG
        if fixture {
            let variables = [
                Self.rootVariable, Self.feedVariable, SuiteIsolation.dataRootVariable, SuiteIsolation.keychainRunVariable, AgentJobChoice.variable,
                "FABRIC_WINDOW_SCREEN", "FABRIC_SUITE_ATTENTION", "FABRIC_SUITE_FRAMES", "FABRIC_APP_REPORT", "FABRIC_SUITE_DRIVER",
            ]
            let options = variables.compactMap { key in environment[key].map { ["--env", "\(key)=\($0)"] } }.flatMap { $0 }
            return (options, ["--args", "--no-agent-registration"], environment.filter { $0.key != Self.modeVariable })
        }
        #endif
        return ([], [], environment)
    }

    fileprivate var inputIdle: Duration {
        if fixture {
            let state = try? UpdateFiles.read(root.appending(path: "activity.json"), as: RehearsalActivity.self, limit: 256)
            return .seconds(state?.idleSeconds ?? 600)
        }
        return SystemInputIdle().idleNow()
    }
}

private struct RehearsalRecovery: Codable {
    let transaction: UUID
    let process: Int32
}

private struct RehearsalPreferences: Codable {
    let checks: Bool?
    let installs: Bool?
}

private struct RehearsalActivity: Decodable {
    let idleSeconds: Int
}

private struct UpdatePresence: Codable, Sendable {
    let process: Int32
    let startSeconds: UInt64
    let startMicroseconds: UInt64
    let stamp: String
    let ready: Bool
    let parked: Bool
    let activity: UpdateSession.AppActivity?
    let quietSince: TimeInterval?

    var isAlive: Bool {
        guard process > 0, let current = ProcessKernel.record(of: process) else { return false }
        return current.state != .exited && current.startSeconds == startSeconds && current.startMicroseconds == startMicroseconds
    }
}

private struct UpdateAcknowledgement: Codable, Sendable {
    let transaction: UUID
    let process: Int32
    let stamp: String
}

private actor InstalledUpdateRuntime: UpdateRuntime {
    let session: UpdateSession
    let clock: UpdateClock
    private var participants: [UpdateRole: UpdatePresence] = [:]
    private var pending: UUID?

    init(session: UpdateSession, clock: UpdateClock) {
        self.session = session
        self.clock = clock
    }

    func state() -> UpdateRuntimeState {
        let gui = session.active(.app)
        let worker = session.active(.worker)
        let workerSafeFor = worker?.quietSince.map { Duration.seconds(max(0, clock.uptime() - $0)) } ?? .zero
        return UpdateRuntimeState(guiRunning: gui != nil, systemIdle: session.inputIdle, workerSafeFor: workerSafeFor,
                                  callActive: gui?.activity?.callActive == true,
                                  canCheckpoint: (gui != nil || worker != nil) &&
                                      (gui == nil || (gui?.ready == true && gui?.activity?.canCheckpoint == true)) &&
                                      (worker == nil || worker?.ready == true),
                                  insufficientPower: false, lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }

    func prepare(_ transaction: UUID) throws -> UpdatePreparation {
        guard state().canCheckpoint else { throw UpdateProblem.busy }
        participants = [.app: session.active(.app), .worker: session.active(.worker)].compactMapValues { $0 }
        pending = transaction
        return UpdatePreparation(intent: .init(window: participants[.app]?.activity?.window ?? .quit,
                                               workerWasAuthorized: participants[.worker] != nil),
                                 runningRoles: Set(participants.keys))
    }

    func drain(_ transaction: UUID) async throws -> [UpdateDrainAck] {
        guard pending == transaction else { throw UpdateProblem.busy }
        let deadline = clock.uptime() + 27
        var workerRespawnDeadline: TimeInterval?
        while clock.uptime() < deadline {
            let acks = participants.compactMap { role, presence in session.checkedAck(role, transaction: transaction, presence: presence) }
            if acks.count == participants.count, participants.values.allSatisfy({ !$0.isAlive }) {
                // Give the unique KeepAlive job a short chance to prove that its old stamp parks before ownership.
                guard participants[.worker] != nil else { return acks }
                if session.active(.worker)?.parked == true { return acks }
                let delay = workerRespawnDeadline ?? min(clock.uptime() + 3, deadline)
                workerRespawnDeadline = delay
                if clock.uptime() >= delay { return acks }
            }
            try await clock.sleep(.milliseconds(100))
        }
        throw UpdateProblem.busy
    }

    func readyToExchange(_ transaction: UUID, manual: Bool) -> Bool {
        guard pending == transaction, session.active(.app)?.parked != true else { return false }
        return manual || (participants[.app] == nil || session.inputIdle >= .seconds(600)) && !ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    func resume(_ intent: UpdateResumeIntent, expecting stamp: String) async throws {
        try await session.resume(intent, expecting: stamp, clock: clock)
    }
}

struct RehearsalReleaseSource: UpdateLookingUp {
    let root: URL
    let time: TimeSource

    func latest(cached: LatestResponse?, installed: UpdateVersion, architecture: UpdateArchitecture) async throws -> (LatestUpdate, LatestResponse) {
        let hold = root.appending(path: "hold-latest")
        let journalPath = root.appending(path: ".Fabric.Update/transaction.json")
        if FileManager.default.fileExists(atPath: hold.path),
           let journal = try UpdateFiles.read(journalPath, as: UpdateInstallJournal.self, limit: 32_768),
           journal.phase == .draining {
            try UpdateFiles.write(journal.id, to: root.appending(path: "revalidate-paused.json"))
            let clock = OpenedClock.continuous(of: time)
            while FileManager.default.fileExists(atPath: hold.path) {
                try await clock.sleep(for: .milliseconds(100))
            }
        }
        let latest = root.appending(path: "Latest.json")
        guard let data = try? Data(contentsOf: latest), data.count <= GitHubLatestRelease.maxResponseBytes else { throw UpdateProblem.unavailable }
        return (try GitHubLatestRelease.select(data, installed: installed, architecture: architecture),
                LatestResponse(body: data, etag: nil, modified: nil))
    }
}

private struct RehearsalImageSource: UpdateFetching {
    let root: URL

    func download(_ offer: UpdateOffer, into directory: URL, manual: Bool, progress: @Sendable (Int64) throws -> Void) async throws -> URL {
        let source = root.appending(path: "Candidate.dmg")
        let output = directory.appending(path: "installer.dmg")
        guard try UpdateDownload.verify(source, identity: offer.identity) else { throw UpdateProblem.invalidDownload }
        if FileManager.default.fileExists(atPath: output.path) { try FileManager.default.removeItem(at: output) }
        try FileManager.default.copyItem(at: source, to: output)
        try progress(offer.identity.size)
        return output
    }
}

private enum UpdateProcess {
    private static func child(_ url: URL, _ arguments: [String], environment: [String: String]) -> Process {
        let process = Process()
        process.executableURL = url
        process.arguments = arguments
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return process
    }

    static func start(_ url: URL, _ arguments: [String], environment: [String: String]) throws -> Process {
        let process = child(url, arguments, environment: environment)
        try process.run()
        return process
    }

    static func run(_ url: URL, _ arguments: [String], environment: [String: String]) async throws -> Int32 {
        let process = child(url, arguments, environment: environment)
        return try await ExternalWait.wait(on: "softwareUpdates.child") { (resumer: TrackedResumer<Int32, any Error>) in
            process.terminationHandler = { finished in resumer.resume(returning: finished.terminationStatus) }
            do { try process.run() }
            catch { resumer.resume(throwing: error) }
        }
    }
}

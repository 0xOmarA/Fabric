package import FabricCore
package import Foundation
internal import Dispatch
internal import FabricRuntime
internal import FabricStore
internal import Darwin

/// The local A-to-B rehearsal pairs Fabric Tests builds with a unique data root and launchd job.
package struct UpdateRehearsal: Sendable {
    #if DEBUG
    private static let rootVariable = "FABRIC_UPDATE_REHEARSAL_ROOT"
    private static let modeVariable = "FABRIC_UPDATE_REHEARSAL_MODE"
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

    /// A rehearsal requires a test-suite bundle at the exact canonical path in a fresh temporary workspace.
    package static func read(
        bundle: Bundle = .main, environment: [String: String] = ProcessInfo.processInfo.environment, time: TimeSource
    ) throws -> Self? {
        #if DEBUG
        guard BuildIdentity.channel == .tests, let path = environment[rootVariable] else { return nil }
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
        let data = root.appending(path: "Data", directoryHint: .isDirectory)
        let target = root.appending(path: "Fabric.app", directoryHint: .isDirectory)
        let bundleID = "app.fabric.mac.updates.\(run.uuidString.lowercased())"
        guard bundle.bundleURL.standardizedFileURL.path == target.path, bundle.bundleIdentifier == bundleID,
              environment[AgentJobChoice.variable] == bundleID + ".agent",
              environment[SuiteIsolation.dataRootVariable] == path + "/Data",
              environment[SuiteIsolation.keychainRunVariable] == run.uuidString.lowercased() else {
            throw UpdateProblem.protectedLocation
        }
        _ = try SuiteIsolation.check(environment: environment)
        try UpdateFiles.makePrivateDirectory(root)
        try UpdateFiles.makePrivateDirectory(data)
        let verifier = RehearsalBundleValidator(bundleID: bundleID)
        let executing = try BundleBuildReader(bundle: bundle).runningBuild()
        let disk = try verifier.validate(target)
        // An already-running old process retains its launch stamp when launchd responds to an exchange.
        guard let rawStamp = bundle.object(forInfoDictionaryKey: BundleBuildReader.key) as? String,
              try BundleBuildReader.stamp(of: rawStamp) == executing else { throw UpdateProblem.couldNotVerify }
        let mode = try environment[modeVariable].map {
            guard let mode = Mode(rawValue: $0) else { throw UpdateProblem.protectedLocation }
            return mode
        } ?? .role
        if mode == .probe, disk.stamp != rawStamp { throw UpdateProblem.couldNotVerify }
        let installation = try UpdateInstallation(target: target, allowedParent: root, mayCoordinate: true)
        return Self(mode: mode, root: root, data: data, bundleID: bundleID, stamp: rawStamp,
                    environment: environment, time: time, installation: installation)
        #else
        return nil
        #endif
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
        var ownerWatch: (any DispatchSourceProcess)?
        defer { ownerWatch?.cancel() }
        while !Task.isCancelled {
            switch try installation.roleAdmission(stamp: stamp) {
            case .running(let lock): return Lease(lock)
            case .replaced: return nil
            case .parked:
                try writePresence(role, ready: false, parked: true)
                try? UpdateFiles.write(stamp, to: root.appending(path: role == .app ? "app-parked.json" : "worker-parked.json"))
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
        #if DEBUG
        var setup = environment
        setup[Self.modeVariable] = Mode.coordinate.rawValue
        let program = installation.target.appending(path: "Contents/MacOS/Fabric")
        let process = Process()
        process.executableURL = program
        process.arguments = [LaunchRole.agentArgument]
        process.environment = setup
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        try UpdateFiles.write(RehearsalRecovery(transaction: transaction, process: process.processIdentifier),
                              to: root.appending(path: "recovery-started.json"))
        #else
        throw UpdateProblem.protectedLocation
        #endif
    }

    /// Report readiness only after the role reaches its normal startup milestone.
    package func observe(_ role: UpdateRole, onDrain: @Sendable (UUID) async -> Bool) async {
        do {
            let watch = try UpdateGateChanges(installation.control)
            defer { withExtendedLifetime(watch) {} }
            var changes = watch.events.makeAsyncIterator()
            try writePresence(role, ready: true)
            while !Task.isCancelled {
                if let journal = try installation.journal(), journal.phase == .draining, journal.old.stamp == stamp {
                    if await onDrain(journal.id) { return }
                    try writePresence(role, ready: false)
                }
                guard await changes.next() != nil else { return }
                // A veto is temporary. The next transaction rechecks the role's actual readiness.
                try writePresence(role, ready: true)
            }
        } catch {
            // With no generation-bound acknowledgement the coordinator must abort.
        }
    }

    package func acknowledge(_ role: UpdateRole, transaction: UUID) {
        guard let journal = try? installation.journal(), journal.id == transaction, journal.phase == .draining,
              journal.old.stamp == stamp else { return }
        try? UpdateFiles.write(RehearsalAck(transaction: transaction, process: getpid(), stamp: stamp), to: ackFile(role))
    }

    /// Fixtures load their job from the runner, outside the GUI’s process coalition.
    /// Record that pairing through Fabric’s ordinary device preference store.
    package func pairWorker() async throws {
        guard mode == .pairWorker, try installation.journal() == nil else { throw UpdateProblem.protectedLocation }
        let paths = FabricPaths(root: data)
        let signals = DistributedProcessSignals(namespace: DistributedProcessSignals.namespace(root: data))
        let preferences = try await DevicePreferences.open(paths, profile: .app, signals: signals)
        let running = try BundleBuildReader.stamp(of: stamp)
        try await preferences.writeStamp(RegistrationStamp(build: running, path: BundlePath(installation.target)))
        try await preferences.setBackgroundDelivery(.on)
    }

    package func configurePreferences() async throws {
        guard mode == .preferences else { throw UpdateProblem.protectedLocation }
        let configuration = try UpdateFiles.read(root.appending(path: "change-preferences.json"), as: RehearsalPreferences.self, limit: 256)
        guard let configuration else { throw UpdateProblem.protectedLocation }
        let installed = try RehearsalBundleValidator(bundleID: bundleID).validate(installation.target).version
        let store = try UpdateDeviceStore(root: data.appending(path: "Software Updates"))
        let updater = UpdateCoordinator(store: store, lookup: RehearsalReleaseSource(root: root, time: time),
                                       installed: installed, architecture: .hardware, clock: .system(time),
                                       canonical: installation.target, mayCheck: true, sameRunningBuild: { true })
        if let checks = configuration.checks { try await updater.setChecks(checks) }
        if let installs = configuration.installs { try await updater.setInstalls(installs) }
    }

    package func probe() throws {
        let disk = try RehearsalBundleValidator(bundleID: bundleID).validate(installation.target)
        guard mode == .probe, disk.stamp == stamp,
              let journal = try installation.journal(), journal.new.stamp == stamp,
              journal.phase == .exchanged || journal.phase == .prepared else { throw UpdateProblem.couldNotVerify }
        try UpdateFiles.write(stamp, to: root.appending(path: "probe.json"))
    }

    /// Runs the normal coordinator with a fixture manifest and image. This process survives both roles' orderly quits.
    package func coordinate() async throws {
        guard mode == .coordinate else { throw UpdateProblem.protectedLocation }
        let version = try RehearsalBundleValidator(bundleID: bundleID).validate(installation.target).version
        let clock = UpdateClock.system(time)
        let fixtureClock = UpdateClock(wall: clock.wall, jitter: { _ in 0 }, uptime: clock.uptime, boot: clock.boot, sleep: clock.sleep)
        let store = try UpdateDeviceStore(root: data.appending(path: "Software Updates"))
        let source = RehearsalReleaseSource(root: root, time: time)
        let validator = RehearsalBundleValidator(bundleID: bundleID)
        let staging = UpdateStaging(installation: installation, images: UpdateDiskImages(), validator: validator)
        let runtime = RehearsalRuntime(session: self, clock: fixtureClock)
        let engine = UpdateExchange(installation: installation, validator: validator, runtime: runtime, probe: { target, build in
            try await runProbe(target: target, expected: build.stamp)
        }, clock: fixtureClock)
        if let journal = try installation.journal(), journal.phase != .finished, journal.phase != .aborted {
            try await engine.recover()
            try recordCompletion()
            return
        }
        let delivery = UpdateDelivery(store: store, source: source, staging: staging, exchange: engine,
                                      fetcher: RehearsalImageSource(root: root), installed: version, architecture: .hardware,
                                      clock: fixtureClock, unmetered: { true })
        let target = installation.target
        let coordinator = UpdateCoordinator(store: store, lookup: source, installed: version, architecture: .hardware,
                                            clock: fixtureClock, canonical: target, mayCheck: true, delivery: delivery,
                                            sameRunningBuild: { (try? validator.validate(target).version) == version })
        // The harness publishes Latest after seeding. Nothing acts before then, and the switches keep their defaults.
        while !Task.isCancelled {
            await coordinator.tick(role: .worker)
            if try recordCompletion() { return }
            try await fixtureClock.sleep(.milliseconds(250))
        }
    }

    @discardableResult
    private func recordCompletion() throws -> Bool {
        guard let journal = try installation.journal(), journal.phase == .finished else { return false }
        try UpdateFiles.write(journal.new.stamp, to: root.appending(path: "completed.json"))
        return true
    }

    private func runProbe(target: URL, expected: String) async throws {
        #if DEBUG
        let hold = root.appending(path: "hold-probe")
        let clock = OpenedClock.continuous(of: time)
        while FileManager.default.fileExists(atPath: hold.path) {
            try await clock.sleep(for: .milliseconds(100))
        }
        var probeEnvironment = environment
        probeEnvironment[Self.modeVariable] = Mode.probe.rawValue
        let program = target.appending(path: "Contents/MacOS/Fabric")
        let status = try await RehearsalProcess.run(program, [LaunchRole.agentArgument], environment: probeEnvironment)
        let receipt = try UpdateFiles.read(root.appending(path: "probe.json"), as: String.self, limit: 256)
        guard status == 0, receipt == expected else { throw UpdateProblem.couldNotVerify }
        #else
        throw UpdateProblem.protectedLocation
        #endif
    }

    fileprivate func active(_ role: UpdateRole) -> RehearsalPresence? {
        guard let presence = try? UpdateFiles.read(presenceFile(role), as: RehearsalPresence.self, limit: 4096),
              presence.process > 0, kill(presence.process, 0) == 0 else { return nil }
        return presence
    }

    fileprivate func checkedAck(_ role: UpdateRole, transaction: UUID, presence: RehearsalPresence) -> UpdateDrainAck? {
        guard let ack = try? UpdateFiles.read(ackFile(role), as: RehearsalAck.self, limit: 4096),
              ack.transaction == transaction, ack.stamp == presence.stamp, ack.process == presence.process else { return nil }
        return UpdateDrainAck(transaction: transaction, role: role, stamp: ack.stamp, checkpointed: true)
    }

    private func writePresence(_ role: UpdateRole, ready: Bool, parked: Bool = false) throws {
        try UpdateFiles.write(RehearsalPresence(process: getpid(), stamp: stamp, ready: ready, parked: parked), to: presenceFile(role))
    }

    private func presenceFile(_ role: UpdateRole) -> URL { root.appending(path: role == .app ? "app.json" : "worker.json") }
    private func ackFile(_ role: UpdateRole) -> URL { root.appending(path: role == .app ? "app-drained.json" : "worker-drained.json") }

    fileprivate func resume(_ intent: UpdateResumeIntent, expecting stamp: String, clock: UpdateClock) async throws {
        #if DEBUG
        // Wake old workers parked at the gate after the helper drops its exclusive lock.
        try UpdateFiles.write(stamp, to: installation.control.appending(path: "resume-pulse.json"))
        if intent.window != .quit, active(.app)?.stamp != stamp {
            var setup = environment
            setup.removeValue(forKey: Self.modeVariable)
            let variables = [
                Self.rootVariable, SuiteIsolation.dataRootVariable, SuiteIsolation.keychainRunVariable, AgentJobChoice.variable,
                "FABRIC_WINDOW_SCREEN", "FABRIC_SUITE_ATTENTION", "FABRIC_SUITE_FRAMES", "FABRIC_APP_REPORT", "FABRIC_SUITE_DRIVER",
            ]
            let flags = variables.compactMap { key in setup[key].map { ["--env", "\(key)=\($0)"] } }.flatMap { $0 }
            let arguments = ["-g", "-j", "-n"] + flags + [installation.target.path, "--args", "--no-agent-registration"]
            guard try await RehearsalProcess.run(URL(filePath: "/usr/bin/open"), arguments, environment: setup) == 0 else {
                throw UpdateProblem.needsRepair
            }
        }
        let deadline = clock.uptime() + 30
        while clock.uptime() < deadline {
            let gui = active(.app)
            let worker = active(.worker)
            let guiReady = intent.window == .quit || (gui?.stamp == stamp && gui?.ready == true)
            let workerReady = !intent.workerWasAuthorized || (worker?.stamp == stamp && worker?.ready == true)
            if guiReady && workerReady { return }
            try await clock.sleep(.milliseconds(100))
        }
        throw UpdateProblem.needsRepair
        #else
        throw UpdateProblem.protectedLocation
        #endif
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

private struct RehearsalPresence: Codable, Sendable {
    let process: Int32
    let stamp: String
    let ready: Bool
    let parked: Bool
}

private struct RehearsalAck: Codable, Sendable {
    let transaction: UUID
    let process: Int32
    let stamp: String
}

private actor RehearsalRuntime: UpdateRuntime {
    let session: UpdateRehearsal
    let clock: UpdateClock
    private var participants: [UpdateRole: RehearsalPresence] = [:]
    private var pending: UUID?
    private var workerOnlySince: TimeInterval?

    init(session: UpdateRehearsal, clock: UpdateClock) {
        self.session = session
        self.clock = clock
    }

    func state() -> UpdateRuntimeState {
        let gui = session.active(.app)
        let worker = session.active(.worker)
        if gui != nil || worker?.ready != true {
            workerOnlySince = nil
        } else if workerOnlySince == nil {
            workerOnlySince = clock.uptime()
        }
        let workerSafeFor = workerOnlySince.map { Duration.seconds(max(0, clock.uptime() - $0)) } ?? .zero
        return UpdateRuntimeState(guiRunning: gui != nil, systemIdle: .seconds(600), workerSafeFor: workerSafeFor, callActive: false,
                                  canCheckpoint: (gui != nil || worker != nil) && (gui == nil || gui?.ready == true) &&
                                      (worker == nil || worker?.ready == true),
                                  insufficientPower: false, lowPowerMode: false)
    }

    func prepare(_ transaction: UUID) throws -> UpdatePreparation {
        guard state().canCheckpoint else { throw UpdateProblem.busy }
        participants = [.app: session.active(.app), .worker: session.active(.worker)].compactMapValues { $0 }
        pending = transaction
        return UpdatePreparation(intent: .init(window: participants[.app] == nil ? .quit : .hidden,
                                               workerWasAuthorized: participants[.worker] != nil),
                                 runningRoles: Set(participants.keys))
    }

    func drain(_ transaction: UUID) async throws -> [UpdateDrainAck] {
        guard pending == transaction else { throw UpdateProblem.busy }
        let deadline = clock.uptime() + 27
        var workerRespawnDeadline: TimeInterval?
        while clock.uptime() < deadline {
            let acks = participants.compactMap { role, presence in session.checkedAck(role, transaction: transaction, presence: presence) }
            if acks.count == participants.count, participants.values.allSatisfy({ kill($0.process, 0) != 0 }) {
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

    func readyToExchange(_ transaction: UUID) -> Bool { pending == transaction }

    func resume(_ intent: UpdateResumeIntent, expecting stamp: String) async throws {
        try await session.resume(intent, expecting: stamp, clock: clock)
    }
}

private struct RehearsalReleaseSource: UpdateLookingUp {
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

private struct RehearsalBundleValidator: UpdateBundleValidating {
    let bundleID: String

    func validate(_ bundle: URL) throws -> UpdateBundle {
        let plist = bundle.appending(path: "Contents/Info.plist")
        let data = try Data(contentsOf: plist)
        let info = try PropertyListDecoder().decode(Metadata.self, from: data)
        let stamp = info.FabricBuildID
        guard info.CFBundleIdentifier == bundleID, info.FabricTestSuite == "gui",
              let version = UpdateVersion(info.CFBundleShortVersionString),
              let build = UInt64(info.CFBundleVersion),
              FileManager.default.isExecutableFile(atPath: bundle.appending(path: "Contents/MacOS/Fabric").path) else {
            throw UpdateProblem.couldNotVerify
        }
        _ = try BundleBuildReader.stamp(of: stamp)
        return UpdateBundle(stamp: stamp, version: version, build: build)
    }

    private struct Metadata: Decodable {
        let CFBundleIdentifier: String
        let FabricTestSuite: String
        let FabricBuildID: String
        let CFBundleShortVersionString: String
        let CFBundleVersion: String
    }
}

private enum RehearsalProcess {
    static func run(_ url: URL, _ arguments: [String], environment: [String: String]) async throws -> Int32 {
        let process = Process()
        process.executableURL = url
        process.arguments = arguments
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { finished in continuation.resume(returning: finished.terminationStatus) }
            do { try process.run() }
            catch { continuation.resume(throwing: error) }
        }
    }
}

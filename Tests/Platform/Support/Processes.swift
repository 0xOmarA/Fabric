import FabricTestScratch
import Foundation
import Synchronization

/// What a finished child process produced.
struct ProcessOutcome: Sendable {
    /// Exit status of the process.
    let status: Int32
    /// Everything the process wrote to standard output.
    let standardOutput: String
    /// Everything the process wrote to standard error.
    let standardError: String
}

/// Runs tools and repository scripts for the platform checks.
enum Processes {
    /// The environment children inherit. `FABRIC_SCRATCH_PATH` is dropped: the outer `swift test` holds that
    /// build folder's lock, so a child that ran SwiftPM there would wait forever.
    static var inheritedEnvironment: [String: String] {
        ProcessInfo.processInfo.environment.filter { $0.key != "FABRIC_SCRATCH_PATH" }
    }

    /// Runs `executable` to completion and returns its output; output goes through files so a chatty child can
    /// never fill a pipe and block. The child's `TMPDIR` is a folder of the same scratch scope: the repository's
    /// scripts and SwiftPM, which a child may start, put `mktemp` folders, lock files and `TemporaryDirectory.*`
    /// folders there, and the test process's own `TMPDIR` would keep them for good. With a `timeout`, a child still running at its end is terminated and the
    /// call throws `timedOut`, so a child blocked on a dialog nobody answers cannot stall an unattended run.
    /// `environment` is added to the inherited one (AA-P5 sets `DYLD_INSERT_LIBRARIES` through it).
    static func run(
        _ executable: URL, arguments: [String] = [], environment: [String: String] = [:], timeout: Duration? = nil
    ) throws(PlatformCheckError) -> ProcessOutcome {
        do throws(ScratchScopeFailure<PlatformCheckError>) {
            return try withScratchDirectory(named: "process-output") { (scratch: URL) throws(PlatformCheckError) in
                try run(executable, arguments: arguments, environment: environment, timeout: timeout, outputIn: scratch)
            }
        } catch {
            throw error.folded { .fileFailed("cannot create a scratch folder for \(executable.lastPathComponent): \($0)") }
        }
    }

    /// Runs `executable` with its output files in `scratch`, a folder of the caller's scope.
    private static func run(
        _ executable: URL, arguments: [String], environment: [String: String], timeout: Duration?, outputIn scratch: URL
    ) throws(PlatformCheckError) -> ProcessOutcome {
        let outputURL = scratch.appending(path: "stdout")
        let errorURL = scratch.appending(path: "stderr")
        do {
            try Data().write(to: outputURL)
            try Data().write(to: errorURL)
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments
            let temporaryFolder = scratch.appending(path: "tmp", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: temporaryFolder, withIntermediateDirectories: true)
            process.environment = inheritedEnvironment
                .merging(["TMPDIR": temporaryFolder.path(percentEncoded: false)]) { _, new in new }
                .merging(environment) { _, new in new }
            let output = try FileHandle(forWritingTo: outputURL)
            let error = try FileHandle(forWritingTo: errorURL)
            process.standardOutput = output
            process.standardError = error
            process.standardInput = FileHandle.nullDevice
            try process.run()
            if let timeout {
                let deadline = ContinuousClock.now + timeout
                while process.isRunning, ContinuousClock.now < deadline {
                    Thread.sleep(forTimeInterval: 0.1)
                }
                if process.isRunning {
                    process.terminate()
                    process.waitUntilExit()
                    throw PlatformCheckError.timedOut("\(executable.lastPathComponent) to exit within \(timeout)")
                }
            }
            process.waitUntilExit()
            try output.close()
            try error.close()
            return ProcessOutcome(
                status: process.terminationStatus,
                standardOutput: try String(contentsOf: outputURL, encoding: .utf8),
                standardError: try String(contentsOf: errorURL, encoding: .utf8))
        } catch let failure as PlatformCheckError {
            throw failure
        } catch {
            throw .processFailed("\(executable.path()): \(error)")
        }
    }

    /// One child of `runTogether(_:)`.
    struct Launch {
        /// The executable.
        let executable: URL
        /// Its arguments.
        let arguments: [String]
        /// Variables added to the inherited environment.
        let environment: [String: String]
    }

    /// Starts every launch at once, then returns each outcome, in order, once all have exited, so independent
    /// children that each take a second (AA-P5's main-executable leg) cost one second together. Like `run`, output goes
    /// through files and each child gets a `TMPDIR` of the same scratch scope.
    static func runTogether(_ launches: [Launch]) throws(PlatformCheckError) -> [ProcessOutcome] {
        do throws(ScratchScopeFailure<PlatformCheckError>) {
            return try withScratchDirectory(named: "process-output") { (scratch: URL) throws(PlatformCheckError) in
                var started: [StartedChild] = []
                for (index, launch) in launches.enumerated() {
                    started.append(try StartedChild.start(launch, outputIn: scratch.appending(path: "\(index)", directoryHint: .isDirectory)))
                }
                return try started.map { child throws(PlatformCheckError) in try child.finish() }
            }
        } catch {
            throw error.folded { .fileFailed("cannot create a scratch folder for \(launches.count) children: \($0)") }
        }
    }

    /// Runs a script of the repository's `scripts/` folder.
    ///
    /// Scripts that build (`bundle.sh`, `bundle-test-driver.sh`) take the suite's build lock first, so checks that run
    /// in parallel never build into the same SwiftPM folder at once (`build/platform-swiftpm`, whose build database
    /// refuses a second writer with "database is locked"); the lock is held only for the build, never for a wait on the
    /// interface.
    static func script(_ name: String, _ arguments: [String]) throws(PlatformCheckError) -> ProcessOutcome {
        let url = Repository.root.appending(path: "scripts/\(name)")
        guard buildingScripts.contains(name) else {
            return try run(url, arguments: arguments)
        }
        return try buildLock.withLock { _ throws(PlatformCheckError) in try run(url, arguments: arguments) }
    }

    /// The scripts that build into the suite's SwiftPM folder.
    static let buildingScripts: Set<String> = ["bundle.sh", "bundle-test-driver.sh"]

    /// Serialises the suite's builds within its test process.
    static let buildLock = Mutex<Void>(())

    /// Runs a tool by absolute path and fails unless it exits with status 0.
    @discardableResult
    static func tool(_ path: String, _ arguments: [String]) throws(PlatformCheckError) -> ProcessOutcome {
        let outcome = try run(URL(filePath: path), arguments: arguments)
        guard outcome.status == 0 else {
            throw .processFailed("\(path) \(arguments.joined(separator: " ")) exited \(outcome.status): \(outcome.standardError)")
        }
        return outcome
    }

    /// Whether a process with this pid exists (`kill(pid, 0)`).
    static func isAlive(_ pid: Int32) -> Bool {
        kill(pid, 0) == 0
    }

    /// Whether `pid` ends within `timeout`, polling every 200 ms.
    static func awaitExit(of pid: Int32, within timeout: Duration) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline, isAlive(pid) {
            try? await Task.sleep(for: .milliseconds(200))
        }
        return !isAlive(pid)
    }
}

/// A child `Processes.runTogether` started, with the files its output goes to.
private struct StartedChild {
    /// The running process.
    let process: Process
    /// Its standard output file.
    let outputURL: URL
    /// Its standard error file.
    let errorURL: URL
    /// The open handles of both files, closed once it exits.
    let handles: [FileHandle]

    /// Starts `launch` with its output files and `TMPDIR` in `folder`.
    static func start(_ launch: Processes.Launch, outputIn folder: URL) throws(PlatformCheckError) -> StartedChild {
        let outputURL = folder.appending(path: "stdout")
        let errorURL = folder.appending(path: "stderr")
        let temporaryFolder = folder.appending(path: "tmp", directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: temporaryFolder, withIntermediateDirectories: true)
            try Data().write(to: outputURL)
            try Data().write(to: errorURL)
            let output = try FileHandle(forWritingTo: outputURL)
            let error = try FileHandle(forWritingTo: errorURL)
            let process = Process()
            process.executableURL = launch.executable
            process.arguments = launch.arguments
            process.environment = Processes.inheritedEnvironment
                .merging(["TMPDIR": temporaryFolder.path(percentEncoded: false)]) { _, new in new }
                .merging(launch.environment) { _, new in new }
            process.standardOutput = output
            process.standardError = error
            process.standardInput = FileHandle.nullDevice
            try process.run()
            return StartedChild(process: process, outputURL: outputURL, errorURL: errorURL, handles: [output, error])
        } catch {
            throw .processFailed("\(launch.executable.path()): \(error)")
        }
    }

    /// Waits for the child to exit and reads what it wrote.
    func finish() throws(PlatformCheckError) -> ProcessOutcome {
        process.waitUntilExit()
        do {
            try handles.forEach { try $0.close() }
            return ProcessOutcome(
                status: process.terminationStatus,
                standardOutput: try String(contentsOf: outputURL, encoding: .utf8),
                standardError: try String(contentsOf: errorURL, encoding: .utf8))
        } catch {
            throw .processFailed("\(outputURL.path()): \(error)")
        }
    }
}

/// Why a platform check could not do what it set out to do (as opposed to observing a wrong answer).
enum PlatformCheckError: Error, CustomStringConvertible {
    /// A child process could not be started or failed.
    case processFailed(String)
    /// An expected record did not appear in time.
    case timedOut(String)
    /// A file of the check could not be read or written.
    case fileFailed(String)
    /// The test driver is not trusted for Accessibility; the text is the owner's one-time step.
    case accessibilityNotGranted(String)
    /// The test driver answered something other than what the check needs.
    case driverFailed(String)
    /// A setting the driver changed is still changed and cannot be restored; the text names it.
    case settingsStillChanged(String)
    /// The check runs outside the platform run that holds the machine-wide lock (`PlatformState.runLock`); the text
    /// says why.
    case runNotLocked(String)

    /// The reason, as the test failure shows it.
    var description: String {
        switch self {
        case .processFailed(let reason): "process failed: \(reason)"
        case .timedOut(let reason): "timed out waiting for \(reason)"
        case .fileFailed(let reason): "file failed: \(reason)"
        case .accessibilityNotGranted(let instruction): "Accessibility is not granted to the test driver. \(instruction)"
        case .driverFailed(let reason): "test driver: \(reason)"
        case .settingsStillChanged(let reason): "settings still changed: \(reason)"
        case .runNotLocked(let reason): "platform run not locked: \(reason)"
        }
    }
}

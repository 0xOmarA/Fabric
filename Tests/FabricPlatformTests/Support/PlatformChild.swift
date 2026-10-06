import Darwin
import Foundation

/// A second OS process for the two-process tests of this target: this same test bundle, started again through the
/// Swift Testing helper with a filter that selects only `PlatformChildProcess`, with environment values naming its
/// scenario, the folder it reports into and the namespace or subsystem it uses. Parent and child coordinate through
/// marker files in the folder, so every wait is on a real signal.
struct PlatformChild {
    /// The environment value naming the scenario.
    static let scenarioVariable = "FABRIC_PLATFORM_CHILD_SCENARIO"
    /// The environment value naming the folder.
    static let folderVariable = "FABRIC_PLATFORM_CHILD_FOLDER"
    /// The environment value naming the signal namespace or the log subsystem.
    static let namespaceVariable = "FABRIC_PLATFORM_CHILD_NAMESPACE"

    /// The running child.
    let process: Process
    /// The folder it reports into.
    let folder: URL

    /// Starts the child for `scenario` reporting into `folder`, using `namespace`.
    static func start(_ scenario: PlatformChildScenario, folder: URL, namespace: String) throws -> PlatformChild {
        let arguments = ProcessInfo.processInfo.arguments
        guard let bundleFlag = arguments.firstIndex(of: "--test-bundle-path"), bundleFlag + 1 < arguments.count, let helper = arguments.first else {
            throw PlatformChildError.unsupportedRunner(arguments)
        }
        let bundle = arguments[bundleFlag + 1]
        let process = Process()
        process.executableURL = URL(filePath: helper)
        process.arguments = ["--test-bundle-path", bundle, "--filter", "PlatformChildProcess", bundle, "--testing-library", "swift-testing"]
        var environment = ProcessInfo.processInfo.environment
        environment[scenarioVariable] = scenario.rawValue
        environment[folderVariable] = folder.path(percentEncoded: false)
        environment[namespaceVariable] = namespace
        environment["TMPDIR"] = folder.path(percentEncoded: false)
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        return PlatformChild(process: process, folder: folder)
    }

    /// Waits for the marker `name` and returns its text; fails when the child exits first or the deadline passes.
    func marker(_ name: String, timeout: Duration = .seconds(120)) async throws -> String {
        let url = folder.appending(path: name)
        let deadline = ContinuousClock.now + timeout
        while !FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            guard ContinuousClock.now < deadline, process.isRunning else {
                throw PlatformChildError.markerMissing(name)
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// Waits for the child to exit, killing it if it is still running after `timeout`.
    func finish(timeout: Duration = .seconds(60)) async {
        let deadline = ContinuousClock.now + timeout
        while process.isRunning, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        if process.isRunning {
            _ = Darwin.kill(process.processIdentifier, SIGKILL)
        }
        process.waitUntilExit()
    }
}

/// What a child process does.
enum PlatformChildScenario: String {
    /// Receives signals over `DistributedProcessSignals`, writes them down after the terminator and answers with
    /// `agentStatusChanged`.
    case signalEcho
    /// Logs markers under the test's subsystem and exports its own process store.
    case logExport

    /// The scenario this process was started for, if it is a child.
    static var current: PlatformChildScenario? {
        ProcessInfo.processInfo.environment[PlatformChild.scenarioVariable].flatMap(PlatformChildScenario.init(rawValue:))
    }
}

/// The child's environment values.
struct PlatformChildEnvironment {
    /// The folder it reports into.
    let folder: URL
    /// The namespace or subsystem.
    let namespace: String

    /// The values of this process.
    static func current() throws -> PlatformChildEnvironment {
        let environment = ProcessInfo.processInfo.environment
        guard let folder = environment[PlatformChild.folderVariable], let namespace = environment[PlatformChild.namespaceVariable] else {
            throw PlatformChildError.notAChild
        }
        return PlatformChildEnvironment(folder: URL(filePath: folder), namespace: namespace)
    }

    /// Writes `text` to the marker `name` atomically, so the parent never reads half of it.
    func write(_ text: String, to name: String) throws {
        try text.write(to: folder.appending(path: name), atomically: true, encoding: .utf8)
    }
}

/// Why a child process could not be used.
enum PlatformChildError: Error {
    /// The test runner's arguments do not name a test bundle.
    case unsupportedRunner([String])
    /// The child did not create a marker in time, or exited first.
    case markerMissing(String)
    /// The child's environment values are missing.
    case notAChild
}

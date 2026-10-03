import FabricCore
import FabricStore
import Foundation
import Testing

/// A second OS process for the cross-process store tests (BB-A1, R1-IC-13).
///
/// The child is this same test bundle, started again through the Swift Testing helper with a filter that
/// selects only `StoreChildProcess`, and with environment values naming its scenario and the Fabric root it
/// works on. Parent and child coordinate through marker files in the root, so neither depends on the test
/// runner's own output.
struct ChildProcess {
    /// The environment value naming the scenario.
    static let scenarioVariable = "FABRIC_STORE_CHILD_SCENARIO"
    /// The environment value naming the Fabric root.
    static let rootVariable = "FABRIC_STORE_CHILD_ROOT"

    /// The running child.
    let process: Process
    /// The root it works on.
    let root: URL

    /// Starts the child for `scenario` on `root`.
    static func start(_ scenario: ChildScenario, root: URL) throws -> ChildProcess {
        let arguments = ProcessInfo.processInfo.arguments
        guard let bundleFlag = arguments.firstIndex(of: "--test-bundle-path"), bundleFlag + 1 < arguments.count,
            let helper = arguments.first
        else {
            throw ChildProcessError.unsupportedRunner(arguments)
        }
        let bundle = arguments[bundleFlag + 1]
        let process = Process()
        process.executableURL = URL(filePath: helper)
        process.arguments = [
            "--test-bundle-path", bundle, "--filter", "StoreChildProcess", bundle, "--testing-library", "swift-testing",
        ]
        var environment = ProcessInfo.processInfo.environment
        environment[scenarioVariable] = scenario.rawValue
        environment[rootVariable] = root.path(percentEncoded: false)
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        return ChildProcess(process: process, root: root)
    }

    /// Waits until the marker `name` exists in the root, failing after `timeout`.
    func waitForMarker(_ name: String, timeout: Duration = .seconds(60)) async throws {
        let deadline = ContinuousClock.now + timeout
        while !FileManager.default.fileExists(atPath: root.appending(path: name).path(percentEncoded: false)) {
            guard ContinuousClock.now < deadline, process.isRunning else {
                throw ChildProcessError.markerMissing(
                    name, child: process.isRunning ? .running : .exited(status: process.terminationStatus))
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Creates the marker `name` in the root.
    func signal(_ name: String) throws {
        try Data().write(to: root.appending(path: name))
    }

    /// Waits for the child to exit and returns the text of its result marker.
    func result(timeout: Duration = .seconds(60)) async throws -> String {
        try await waitForMarker(ChildMarker.result, timeout: timeout)
        let deadline = ContinuousClock.now + timeout
        while process.isRunning, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        return try String(contentsOf: root.appending(path: ChildMarker.result), encoding: .utf8)
    }
}

/// What a child process does.
enum ChildScenario: String {
    /// Acquire the store through a replaced lock file, insert the row `child`, report the generation.
    case bumpGenerationAndWrite
    /// Hold a read snapshot until the parent creates the `release` marker, then report the rows seen.
    case holdReadSnapshot

    /// The scenario this process was started for, if it is a child.
    static var current: ChildScenario? {
        ProcessInfo.processInfo.environment[ChildProcess.scenarioVariable].flatMap(ChildScenario.init(rawValue:))
    }
}

/// Marker file names.
enum ChildMarker {
    /// The child's result.
    static let result = "child-result.txt"
    /// The child holds its snapshot.
    static let ready = "child-ready"
    /// The parent asks the child to end its snapshot.
    static let release = "child-release"
}

/// Why a child process could not be used.
enum ChildProcessError: Error {
    /// The test runner's arguments do not name a test bundle.
    case unsupportedRunner([String])
    /// The child did not create a marker in time, or exited first.
    case markerMissing(String, child: ChildState)
}

/// Whether the child was still running when a marker was found missing.
enum ChildState {
    /// The child is still running: the marker timed out.
    case running
    /// The child exited first, with this status.
    case exited(status: Int32)
}

/// The child side: runs only in a process started by `ChildProcess.start`.
@Suite(.serialized)
struct StoreChildProcess {
    /// The child side of the cross-process tests: enabled only in a process that `ChildProcess.start` launched, it runs
    /// the named scenario on the parent's root and writes the result marker the parent waits for.
    @Test(.enabled(if: ChildScenario.current != nil))
    func childRunsTheScenarioItWasStartedFor() async throws {
        // Arrange
        let scenario = try #require(ChildScenario.current)
        let root = URL(filePath: try #require(ProcessInfo.processInfo.environment[ChildProcess.rootVariable]))
        let fixture = try StoreFixture(rootURL: root, creation: .useExisting)

        // Act
        let result = try await Self.run(scenario, fixture: fixture, root: root)
        try result.write(to: root.appending(path: ChildMarker.result), atomically: true, encoding: .utf8)

        // Assert
        #expect(result.isEmpty == false)
    }

    /// Performs `scenario` and returns its result text.
    private static func run(_ scenario: ChildScenario, fixture: StoreFixture, root: URL) async throws -> String {
        switch scenario {
        case .bumpGenerationAndWrite:
            let writer = try await fixture.writer(role: .host)
            try await writer.insertProbe(label: "child")
            return "generation=\(writer.generation.value)"
        case .holdReadSnapshot:
            let readyMarker = root.appending(path: ChildMarker.ready)
            let releaseMarker = root.appending(path: ChildMarker.release).path(percentEncoded: false)
            let seen = try await fixture.readers().read { snapshot throws(StoreFailure) in
                let labels = try snapshot.query(ProbeLabels.all, NoBindings())
                try? Data().write(to: readyMarker)
                while !FileManager.default.fileExists(atPath: releaseMarker) {
                    Thread.sleep(forTimeInterval: 0.01)
                }
                return labels.count
            }
            return "rows=\(seen.value)"
        }
    }
}

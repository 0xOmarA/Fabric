import Darwin
import FabricCore
import FabricSearch
import FabricStore
import FabricWork
import Foundation
import Testing

/// A second OS process that drains the search jobs of a store and is killed at an armed crash point (C95).
///
/// The child is this same test bundle, started again through the Swift Testing helper with a filter that selects
/// only `SearchChildProcess`, with environment values naming the store's root and the crash-point rule
/// (`FABRIC_CRASH_POINTS`) that kills it with `SIGKILL` inside a chunk's transaction. `CrashPoint.reach()` sends
/// itself `SIGKILL` and then calls `_exit(EXIT_FAILURE)`, so a killed child ends either way before Swift Testing
/// prints its summary; nothing after the crash point ran.
struct SearchChild {
    /// The environment value naming the store root; its presence makes a process a child.
    static let rootVariable = "FABRIC_SEARCH_CHILD_ROOT"
    /// The marker a child writes when it drained everything without being killed.
    static let finishedMarker = "child-finished"

    /// The ended child.
    let process: Process
    /// What the child printed.
    let output: String

    /// Whether this process is a child.
    static var isChild: Bool {
        ProcessInfo.processInfo.environment[rootVariable] != nil
    }

    /// Runs the child on `root` with `crashRule` armed, and waits for it to end.
    static func run(root: URL, crashRule: String, timeout: Duration = .seconds(300)) async throws -> SearchChild {
        let arguments = ProcessInfo.processInfo.arguments
        guard let bundleFlag = arguments.firstIndex(of: "--test-bundle-path"), bundleFlag + 1 < arguments.count,
            let helper = arguments.first
        else {
            throw SearchChildError.unsupportedRunner(arguments)
        }
        let bundle = arguments[bundleFlag + 1]
        let process = Process()
        process.executableURL = URL(filePath: helper)
        process.arguments = [
            "--test-bundle-path", bundle, "--filter", "SearchChildProcess", bundle, "--testing-library", "swift-testing",
        ]
        var environment = ProcessInfo.processInfo.environment
        environment[rootVariable] = root.path(percentEncoded: false)
        environment[CrashPoints.environmentVariable] = crashRule
        process.environment = environment
        let logURL = root.appending(path: "child-\(UUID().uuidString).log")
        FileManager.default.createFile(atPath: logURL.path(percentEncoded: false), contents: nil)
        let log = try FileHandle(forWritingTo: logURL)
        process.standardOutput = log
        process.standardError = log
        try process.run()
        let deadline = ContinuousClock.now + timeout
        while process.isRunning {
            guard ContinuousClock.now < deadline else {
                _ = Darwin.kill(process.processIdentifier, SIGKILL)
                throw SearchChildError.timedOut
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        try log.close()
        return SearchChild(process: process, output: try String(contentsOf: logURL, encoding: .utf8))
    }

    /// Whether the child died at its crash point: by `SIGKILL`, or by the crash point's own `_exit(1)` before the
    /// test run reported any result.
    var wasKilled: Bool {
        switch process.terminationReason {
        case .uncaughtSignal: process.terminationStatus == SIGKILL
        case .exit: process.terminationStatus == EXIT_FAILURE && !output.contains("Test run with")
        @unknown default: false
        }
    }
}

/// Why a child process could not be used.
enum SearchChildError: Error {
    /// The test runner's arguments do not name a test bundle.
    case unsupportedRunner([String])
    /// The child did not end in time.
    case timedOut
}

/// The child side: runs only in a process started by `SearchChild.run`.
@Suite(.serialized)
struct SearchChildProcess {
    /// The child side of the kill test: enabled only in a process `SearchChild.run` launched, it opens the store,
    /// drains the search jobs until the armed crash point kills it; reaching the end writes the finished marker,
    /// which the parent treats as a missed kill.
    @Test(.enabled(if: SearchChild.isChild))
    func childDrainsUntilItsCrashPointKillsIt() async throws {
        // Arrange
        let root = URL(filePath: try #require(ProcessInfo.processInfo.environment[SearchChild.rootVariable]))
        let store = try await SearchStore.open(root: root)

        // Act
        _ = try await store.drain()
        try Data().write(to: root.appending(path: SearchChild.finishedMarker))

        // Assert
        #expect(FileManager.default.fileExists(atPath: root.appending(path: SearchChild.finishedMarker).path(percentEncoded: false)))
    }
}

import Darwin
import FabricCore
import FabricStore
import FabricWork
import Foundation
import Testing

/// A second OS process for BB-A11's unit variant: the submitting app, killed before any import.
///
/// The child is this same test bundle, started again through the Swift Testing helper with a filter that
/// selects only `WorkChildProcess`, with environment values naming its scenario and the Fabric root it works
/// on. Parent and child coordinate through marker files in the root.
struct WorkChild {
    /// The environment value naming the scenario.
    static let scenarioVariable = "FABRIC_WORK_CHILD_SCENARIO"
    /// The environment value naming the Fabric root.
    static let rootVariable = "FABRIC_WORK_CHILD_ROOT"
    /// The marker the child writes after its commands are in the inbox: one transaction ID per line.
    static let submittedMarker = "child-submitted.txt"

    /// The running child.
    let process: Process
    /// The root it works on.
    let root: URL

    /// Starts the child for `scenario` on `root`.
    static func start(_ scenario: WorkChildScenario, root: URL) throws -> WorkChild {
        let arguments = ProcessInfo.processInfo.arguments
        guard let bundleFlag = arguments.firstIndex(of: "--test-bundle-path"), bundleFlag + 1 < arguments.count,
            let helper = arguments.first
        else {
            throw WorkChildError.unsupportedRunner(arguments)
        }
        let bundle = arguments[bundleFlag + 1]
        let process = Process()
        process.executableURL = URL(filePath: helper)
        process.arguments = [
            "--test-bundle-path", bundle, "--filter", "WorkChildProcess", bundle, "--testing-library", "swift-testing",
        ]
        var environment = ProcessInfo.processInfo.environment
        environment[scenarioVariable] = scenario.rawValue
        environment[rootVariable] = root.path(percentEncoded: false)
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        return WorkChild(process: process, root: root)
    }

    /// Waits for the marker `name` and returns its text.
    func marker(_ name: String, timeout: Duration = .seconds(60)) async throws -> String {
        let url = root.appending(path: name)
        let deadline = ContinuousClock.now + timeout
        while !FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            guard ContinuousClock.now < deadline, process.isRunning else {
                throw WorkChildError.markerMissing(name)
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// Kills the child with SIGKILL, as the OS kills an app, and waits for it to exit.
    func kill() {
        _ = Darwin.kill(process.processIdentifier, SIGKILL)
        process.waitUntilExit()
    }
}

/// What a child process does.
enum WorkChildScenario: String {
    /// Submit three sends to room R through the inbox, report their transaction IDs, then wait to be killed.
    case submitThreeSends

    /// The scenario this process was started for, if it is a child.
    static var current: WorkChildScenario? {
        ProcessInfo.processInfo.environment[WorkChild.scenarioVariable].flatMap(WorkChildScenario.init(rawValue:))
    }

    /// The bodies of the three sends.
    static let bodies = ["one", "two", "three"]
}

/// Why a child process could not be used.
enum WorkChildError: Error {
    /// The test runner's arguments do not name a test bundle.
    case unsupportedRunner([String])
    /// The child did not create a marker in time, or exited first.
    case markerMissing(String)
}

/// The child side: runs only in a process started by `WorkChild.start`.
@Suite(.serialized)
struct WorkChildProcess {
    /// The child side of BB-A11: enabled only in a process that `WorkChild.start` launched, it submits three sends
    /// through the inbox, writes their transaction IDs into the marker the parent waits for, and waits to be
    /// killed.
    @Test(.enabled(if: WorkChildScenario.current != nil))
    func childSubmitsItsCommandsAndWaitsToBeKilled() async throws {
        // Arrange
        let root = URL(filePath: try #require(ProcessInfo.processInfo.environment[WorkChild.rootVariable]))
        let fixture = try WorkFixture(rootURL: root, creation: .useExisting)
        let submitter = InboxCommandSubmitter(
            inbox: try await fixture.inbox(role: .app), account: fixture.account, role: .app,
            signals: SilentSignals(), localImports: ImportTrigger())
        let room = try TestRooms.r()
        let sends = WorkChildScenario.bodies.map { SendCommand(room: room, body: $0, txnId: .generate()) }
        let commands = try sends.map { try Command($0, lane: .serial(.room(room)), origin: .ui) }

        // Act
        let receipts = try await commands.asyncMap { try await submitter.submit($0) }
        try sends.map(\.txnId.rawValue).joined(separator: "\n").write(
            to: root.appending(path: WorkChild.submittedMarker), atomically: true, encoding: .utf8)

        // Assert
        #expect(receipts.map(\.id) == commands.map(\.id))
        try await Task.sleep(for: .seconds(120))
    }
}

extension Array where Element: Sendable {
    /// Maps every element in order with an async transform.
    func asyncMap<Mapped>(_ transform: (Element) async throws -> Mapped) async rethrows -> [Mapped] {
        var mapped: [Mapped] = []
        for element in self {
            mapped.append(try await transform(element))
        }
        return mapped
    }
}

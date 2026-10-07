import Darwin
import FabricCore
import FabricNotify
import FabricStore
import Foundation
import Testing

/// A second OS process that owns a ledger's store and is killed at an armed crash point of PN 4.3, as `FabricHost`'s
/// `crashAt` kills an owner.
///
/// The child is this same test bundle, started again through the Swift Testing helper with a filter that selects only
/// `LedgerChildProcess`, with environment values naming its scenario and the root it works on, and the rule in
/// `FABRIC_CRASH_POINTS`. Arming the rule in the child alone keeps the crash point away from every other test of the
/// parent process, which runs ledgers of its own in parallel.
///
/// `CrashPoint.reach()` sends itself `SIGKILL` and then calls `_exit(EXIT_FAILURE)`; with other threads running, the
/// exit can win the race against the signal's delivery, so a child that died at its crash point ends either by
/// `SIGKILL` or with status 1 before Swift Testing printed its run summary. Either way nothing after the point ran and
/// the finished marker was never written.
struct LedgerChild {
    /// The environment value naming the scenario.
    static let scenarioVariable = "FABRIC_LEDGER_CHILD_SCENARIO"
    /// The room the scenarios work in.
    static let room = try! RoomId("!child:example.org")
    /// The room's other member.
    static let alice = try! UserId("@alice:example.org")
    /// The environment value naming the root.
    static let rootVariable = "FABRIC_LEDGER_CHILD_ROOT"
    /// The marker a child writes when its scenario ran to the end.
    static let finishedMarker = "child-finished"

    /// How the child ended.
    let termination: Process.TerminationReason
    /// Its exit status or signal.
    let status: Int32
    /// What the child printed.
    let output: String
    /// Whether the finished marker exists.
    let finished: Bool

    /// Runs the child for `scenario` on `root` with `crashRule` armed, and waits for it to end.
    static func run(_ scenario: LedgerChildScenario, root: URL, crashRule: String) async throws -> LedgerChild {
        let arguments = ProcessInfo.processInfo.arguments
        guard let bundleFlag = arguments.firstIndex(of: "--test-bundle-path"), bundleFlag + 1 < arguments.count, let helper = arguments.first else {
            throw LedgerChildError.unsupportedRunner(arguments)
        }
        let bundle = arguments[bundleFlag + 1]
        let process = Process()
        process.executableURL = URL(filePath: helper)
        process.arguments = ["--test-bundle-path", bundle, "--filter", "LedgerChildProcess", bundle, "--testing-library", "swift-testing"]
        var environment = ProcessInfo.processInfo.environment
        environment[scenarioVariable] = scenario.rawValue
        environment[rootVariable] = root.path(percentEncoded: false)
        environment[CrashPoints.environmentVariable] = crashRule
        process.environment = environment
        let logURL = root.appending(path: "child-\(scenario.rawValue).log")
        FileManager.default.createFile(atPath: logURL.path(percentEncoded: false), contents: nil)
        let log = try FileHandle(forWritingTo: logURL)
        process.standardOutput = log
        process.standardError = log
        let ended = AsyncStream<Void>.makeStream()
        process.terminationHandler = { _ in ended.continuation.finish() }
        try process.run()
        for await _ in ended.stream {}
        try log.close()
        return LedgerChild(
            termination: process.terminationReason, status: process.terminationStatus, output: try String(contentsOf: logURL, encoding: .utf8),
            finished: FileManager.default.fileExists(atPath: root.appending(path: finishedMarker).path(percentEncoded: false)))
    }

    /// Whether the child died at its crash point: by `SIGKILL`, or by the crash point's own `_exit(1)` before the test
    /// run reported any result.
    var wasKilled: Bool {
        switch termination {
        case .uncaughtSignal: status == SIGKILL
        case .exit: status == EXIT_FAILURE && !output.contains("Test run with")
        @unknown default: false
        }
    }
}

/// What a child process does.
enum LedgerChildScenario: String {
    /// Owns the store and applies a catch-up segment with one message of `LedgerChild.room`.
    case catchUpSegment
    /// Owns the store and reads the gap-fill assignment of its one gap work row, as the fill's first page does.
    case gapAssignment

    /// The scenario this process was started for, if it is a child.
    static var current: LedgerChildScenario? {
        ProcessInfo.processInfo.environment[LedgerChild.scenarioVariable].flatMap(LedgerChildScenario.init(rawValue:))
    }
}

/// Why a child process could not be used.
enum LedgerChildError: Error {
    /// The test runner's arguments do not name a test bundle.
    case unsupportedRunner([String])
}

/// The child side: runs only in a process started by `LedgerChild.run`.
@Suite(.serialized)
struct LedgerChildProcess {
    /// The child side of the ledger kill tests: enabled only in a process that `LedgerChild.run` launched,
    /// it runs its scenario on the parent's root until the armed crash point kills it; reaching the end writes the
    /// finished marker, which the parent treats as a missed kill.
    @Test(.enabled(if: LedgerChildScenario.current != nil))
    func childRunsUntilItsCrashPointKillsIt() async throws {
        // Arrange
        let scenario = try #require(LedgerChildScenario.current)
        let root = URL(filePath: try #require(ProcessInfo.processInfo.environment[LedgerChild.rootVariable]))
        let fixture = try await LedgerFixture.adopt(root)

        // Act
        switch scenario {
        case .catchUpSegment:
            try await fixture.sync(LedgerChild.room, [.text("$caught", from: LedgerChild.alice, "caught", age: 7_200_000)], origin: LedgerOrigins.catchUp())
        case .gapAssignment:
            let work = try #require(try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.gapWork(in: snapshot) }.first)
            _ = try await fixture.assignment(work.intent)
        }
        await fixture.release()
        try Data().write(to: root.appending(path: LedgerChild.finishedMarker))

        // Assert
        #expect(FileManager.default.fileExists(atPath: root.appending(path: LedgerChild.finishedMarker).path(percentEncoded: false)))
    }
}

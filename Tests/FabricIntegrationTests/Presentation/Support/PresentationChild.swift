import Darwin
import FabricCore
import FabricNotify
import FabricTestDoubles
import Foundation
import Testing

/// A second OS process that owns a poster's store or runs the logout wipe, and is killed at an armed crash point of
/// PN 4.3, as `FabricHost`'s `crashAt` kills an owner.
///
/// The child is this same test bundle, started again through the Swift Testing helper with a filter that selects only
/// `PresentationChildProcess`, with environment values naming its scenario and the root it works on, and the rule in
/// `FABRIC_CRASH_POINTS`. Arming the rule in the child alone keeps the crash point away from every other test of the
/// parent process, which runs reconcilers of its own in parallel.
///
/// `CrashPoint.reach()` sends itself `SIGKILL` and then calls `_exit(EXIT_FAILURE)`; with other threads running, the
/// exit can win the race against the signal's delivery, so a child that died at its crash point ends either by
/// `SIGKILL` or with status 1 before Swift Testing printed its run summary. Either way nothing after the point ran and
/// the finished marker was never written.
struct PresentationChild {
    /// The environment value naming the scenario.
    static let scenarioVariable = "FABRIC_PRESENTATION_CHILD_SCENARIO"
    /// The environment value naming the root.
    static let rootVariable = "FABRIC_PRESENTATION_CHILD_ROOT"
    /// The marker a child writes when its scenario ran to the end.
    static let finishedMarker = "child-finished"
    /// The shared notification center's journal under the root.
    static let centerFile = "notification-center.jsonl"

    /// How the child ended.
    let termination: Process.TerminationReason
    /// Its exit status or signal.
    let status: Int32
    /// What the child printed.
    let output: String
    /// Whether the finished marker exists.
    let finished: Bool

    /// The shared notification center of `root`.
    static func center(in root: URL) -> SharedNotificationCenter {
        SharedNotificationCenter(file: root.appending(path: centerFile))
    }

    /// Runs the child for `scenario` on `root` with `crashRule` armed, and waits for it to end.
    static func run(_ scenario: PresentationChildScenario, root: URL, crashRule: String) async throws -> PresentationChild {
        let arguments = ProcessInfo.processInfo.arguments
        guard let bundleFlag = arguments.firstIndex(of: "--test-bundle-path"), bundleFlag + 1 < arguments.count, let helper = arguments.first else {
            throw PresentationChildError.unsupportedRunner(arguments)
        }
        let bundle = arguments[bundleFlag + 1]
        let process = Process()
        process.executableURL = URL(filePath: helper)
        process.arguments = ["--test-bundle-path", bundle, "--filter", "PresentationChildProcess", bundle, "--testing-library", "swift-testing"]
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
        return PresentationChild(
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
enum PresentationChildScenario: String {
    /// Owns the store and runs one reconciler pass.
    case reconcilerPass
    /// Runs the logout wipe of `PosterFixture.account`.
    case notificationWipe

    /// The scenario this process was started for, if it is a child.
    static var current: PresentationChildScenario? {
        ProcessInfo.processInfo.environment[PresentationChild.scenarioVariable].flatMap(PresentationChildScenario.init(rawValue:))
    }
}

/// Why a child process could not be used.
enum PresentationChildError: Error {
    /// The test runner's arguments do not name a test bundle.
    case unsupportedRunner([String])
}

/// The child side: runs only in a process started by `PresentationChild.run`.
@Suite(.serialized, .scenarioAudit)
struct PresentationChildProcess {
    /// The child side of the presentation kill tests: enabled only in a process that `PresentationChild.run` launched,
    /// it runs its scenario on the parent's root until the armed crash point kills it; reaching the end writes the
    /// finished marker, which the parent treats as a missed kill.
    @Test(.enabled(if: PresentationChildScenario.current != nil))
    func childRunsUntilItsCrashPointKillsIt() async throws {
        // Arrange
        let scenario = try #require(PresentationChildScenario.current)
        let root = URL(filePath: try #require(ProcessInfo.processInfo.environment[PresentationChild.rootVariable]))
        let center = PresentationChild.center(in: root)

        // Act
        switch scenario {
        case .reconcilerPass:
            let fixture = try await PosterFixture.adopt(root, center: center)
            try await fixture.reconciler.pass()
            await fixture.release()
        case .notificationWipe:
            await NotificationWipe(presenter: RecordingPresenter(center: center, build: BuildStamp(bytes: [1]), label: "journal")).removeDelivered(
                account: PosterFixture.account)
        }
        try Data().write(to: root.appending(path: PresentationChild.finishedMarker))

        // Assert
        #expect(FileManager.default.fileExists(atPath: root.appending(path: PresentationChild.finishedMarker).path(percentEncoded: false)))
    }
}

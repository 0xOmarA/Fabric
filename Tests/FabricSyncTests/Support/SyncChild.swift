import Darwin
import FabricCore
import FabricStore
import FabricSync
import FabricWork
import Foundation
import Testing

/// A second OS process that migrates a store and is killed at an armed crash point (C24, C84).
///
/// The child is this same test bundle, started again through the Swift Testing helper with a filter that
/// selects only `SyncChildProcess`, with environment values naming its scenario, the Fabric root it works on
/// and the crash-point rule (`FABRIC_CRASH_POINTS`) that kills it with `SIGKILL` inside a transaction.
///
/// `CrashPoint.reach()` sends itself `SIGKILL` and then calls `_exit(EXIT_FAILURE)`; with other threads
/// running, the exit can win the race against the signal's delivery, so a child that died at its crash point
/// ends either by `SIGKILL` or with status 1 before Swift Testing printed its run summary. Either way nothing
/// after the crash point ran: no transaction committed and the finished marker was never written.
struct SyncChild {
    /// The environment value naming the scenario.
    static let scenarioVariable = "FABRIC_SYNC_CHILD_SCENARIO"
    /// The environment value naming the Fabric root.
    static let rootVariable = "FABRIC_SYNC_CHILD_ROOT"
    /// The marker a child writes when it finished without being killed.
    static let finishedMarker = "child-finished"

    /// The ended child.
    let process: Process
    /// What the child printed.
    let output: String

    /// Runs the child for `scenario` on `root` with `crashRule` armed, and waits for it to end.
    static func run(_ scenario: SyncChildScenario, root: URL, crashRule: String, timeout: Duration = .seconds(120))
        async throws -> SyncChild
    {
        let arguments = ProcessInfo.processInfo.arguments
        guard let bundleFlag = arguments.firstIndex(of: "--test-bundle-path"), bundleFlag + 1 < arguments.count,
            let helper = arguments.first
        else {
            throw SyncChildError.unsupportedRunner(arguments)
        }
        let bundle = arguments[bundleFlag + 1]
        let process = Process()
        process.executableURL = URL(filePath: helper)
        process.arguments = [
            "--test-bundle-path", bundle, "--filter", "SyncChildProcess", bundle, "--testing-library", "swift-testing",
        ]
        var environment = ProcessInfo.processInfo.environment
        environment[scenarioVariable] = scenario.rawValue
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
                throw SyncChildError.timedOut
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        try log.close()
        return SyncChild(process: process, output: try String(contentsOf: logURL, encoding: .utf8))
    }

    /// Whether the child died at its crash point: by `SIGKILL`, or by the crash point's own `_exit(1)` before
    /// the test run reported any result.
    var wasKilled: Bool {
        switch process.terminationReason {
        case .uncaughtSignal: process.terminationStatus == SIGKILL
        case .exit: process.terminationStatus == EXIT_FAILURE && !output.contains("Test run with")
        @unknown default: false
        }
    }
}

/// What a child process does.
enum SyncChildScenario: String {
    /// Run the `ledger` module's pending steps to version 4.
    case migrateLedger
    /// Drain the `eventDigest` data job.
    case drainDigest

    /// The scenario this process was started for, if it is a child.
    static var current: SyncChildScenario? {
        ProcessInfo.processInfo.environment[SyncChild.scenarioVariable].flatMap(SyncChildScenario.init(rawValue:))
    }
}

/// Why a child process could not be used.
enum SyncChildError: Error {
    /// The test runner's arguments do not name a test bundle.
    case unsupportedRunner([String])
    /// The child did not end in time.
    case timedOut
}

/// The module sets the migration scenarios use.
enum MigrationScenarioModules {
    /// The ledger store as the newer build sees it.
    static func ledgerV4() throws -> SchemaModuleSet {
        try SchemaModuleSet.accountStore([LedgerV4Module.self])
    }

    /// The ledger store as the older build created it.
    static func ledgerV1() throws -> SchemaModuleSet {
        try SchemaModuleSet.accountStore([LedgerV1Module.self])
    }

    /// DC's modules with the digest module at version 2.
    static func digestV2() throws -> SchemaModuleSet {
        try SchemaModuleSet.accountStore(AccountSchema.dataCoreModules + [DigestV2Module.self])
    }

    /// DC's modules with the digest module at version 1.
    static func digestV1() throws -> SchemaModuleSet {
        try SchemaModuleSet.accountStore(AccountSchema.dataCoreModules + [DigestV1Module.self])
    }

    /// The data migrations of the digest scenario.
    static func digestMigrations() throws -> DataMigrationCatalog {
        try DataMigrationCatalog([EventDigestBackfill()])
    }

    /// The deferred jobs of the digest scenario.
    static func digestJobs() throws -> DeferredJobRegistry {
        var jobs = DeferredJobRegistry()
        try jobs.register(DataMigrationJob(EventDigestBackfill()))
        return jobs
    }
}

/// The child side: runs only in a process started by `SyncChild.run`.
@Suite(.serialized)
struct SyncChildProcess {
    /// The child side of the migration kill tests: enabled only in a process that `SyncChild.run` launched, it
    /// acquires the store and runs its scenario until the armed crash point kills it; reaching the end writes
    /// the finished marker, which the parent treats as a missed kill.
    @Test(.enabled(if: SyncChildScenario.current != nil))
    func childMigratesUntilItsCrashPointKillsIt() async throws {
        // Arrange
        let scenario = try #require(SyncChildScenario.current)
        let root = URL(filePath: try #require(ProcessInfo.processInfo.environment[SyncChild.rootVariable]))
        let modules =
            switch scenario {
            case .migrateLedger: try MigrationScenarioModules.ledgerV4()
            case .drainDigest: try MigrationScenarioModules.digestV2()
            }
        let fixture = try SchemaFixture(rootURL: root, modules: modules, creation: .useExisting)
        let writer = try await fixture.writer()

        // Act
        switch scenario {
        case .migrateLedger:
            _ = try await fixture.migrator().runPendingSteps(
                writer: writer, context: SchemaFixture.context, trace: TraceID.random())
        case .drainDigest:
            _ = try await JobDrain(
                writer: writer, readers: try fixture.readers(), jobs: try MigrationScenarioModules.digestJobs(),
                role: .app
            , time: .system).drainAvailable()
        }
        try Data().write(to: root.appending(path: SyncChild.finishedMarker))

        // Assert
        #expect(FileManager.default.fileExists(atPath: root.appending(path: SyncChild.finishedMarker).path(percentEncoded: false)))
    }
}

import FabricAccount
import FabricAgentRole
import FabricCore
import FabricNotify
import FabricPlatform
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestTime
import FabricTestScratchTesting
import Foundation
import Testing

/// The agent role's own parts: the status row it writes for the registrar (PN 1.10.2, 1.2.3 step 6), the test-suite
/// settings only test bundles honour (backbone 1.4.1), the phase codes and the relay targets of opened URLs (PN 1.8.7).
@Suite(.scratchDirectory)
struct AgentRolePartsTests {
    /// Every phase rewrites the status row with this build, this pid, one instance per process and the permission read;
    /// a disk build check updates only the disk column.
    @Test func statusRowCarriesThePhaseOneInstanceAndTheDiskBuild() async throws {
        // Arrange
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "agent-root"))
        let store = try await AgentStatusStore.open(paths, profile: .host)
        let running = BuildStamp(bytes: Array(repeating: 1, count: 16))
        let disk = BuildStamp(bytes: Array(repeating: 2, count: 16))
        let recorder = AgentStatusRecorder(store: store, build: running, presenter: FixedPermissionPresenter(.alertsOff))

        // Act
        let launching = await recorder.record(.launching)
        let first = try await store.status()
        _ = await recorder.record(.running)
        await recorder.recordDiskBuild(disk)
        let second = try await store.status()

        // Assert
        #expect(launching == .written)
        guard case .reported(let before) = first, case .reported(let after) = second else {
            Issue.record("no status row was written")
            return
        }
        #expect(before.phase == .known(.launching))
        #expect(after.phase == .known(.running))
        #expect(after.build == running)
        #expect(after.diskBuild == disk)
        #expect(before.diskBuild == running)
        #expect(after.instance == before.instance)
        #expect(after.instance.count == 16)
        #expect(after.pid == ProcessInfo.processInfo.processIdentifier)
        #expect(after.authorization == PresenterAuthorization.alertsOff.rawValue)
    }

    /// A production bundle ignores every test-suite value; a bundle assembled for a suite honours them, and is refused
    /// rather than put on the channel's root without a root of its own (`AgentLaunchRefusalTests`).
    @Test func onlyATestSuiteBundleHonoursTheSuiteEnvironment() throws {
        // Arrange
        let production = try Self.bundle(named: "Production", suite: .none)
        let suite = try Self.bundle(named: "Suite", suite: "gui")
        let environment = [
            "FABRIC_DATA_ROOT": "/Volumes/Scratch/root", "FABRIC_KEYCHAIN_RUN": "run7", "FABRIC_DATA_JOB": "footprint", AgentJobChoice.variable: "app.fabric.run7",
        ]
        let time = ManualTimeSource().timeSource

        // Act
        let productionOptions = try AgentLaunchOptions.read(bundle: production, environment: environment, time: time)
        let suiteOptions = try AgentLaunchOptions.read(bundle: suite, environment: environment, time: time)
        let relative = Result { () throws(SuiteRefusal) in
            try AgentLaunchOptions.read(bundle: suite, environment: ["FABRIC_DATA_ROOT": "relative/root", "FABRIC_KEYCHAIN_RUN": "run7"], time: time)
        }

        // Assert
        #expect(productionOptions.root == .channel)
        #expect(productionOptions.keychain == .channel)
        #expect(productionOptions.dataJob == .released)
        #expect(suiteOptions.dataJob == .footprintFixture)
        #expect(suiteOptions.root == .folder(URL(filePath: "/Volumes/Scratch/root", directoryHint: .isDirectory)))
        #expect(suiteOptions.namespace.prefix == "app.fabric.test.run7")
        #expect(try suiteOptions.paths().root.path(percentEncoded: false) == "/Volumes/Scratch/root/")
        #expect(throws: SuiteRefusal.relativeDataRoot) { try relative.get() }
        #expect(productionOptions.agentJob == .bundleItem)
        #expect(productionOptions.signalNamespace == BuildIdentity.bundleIdentifier)
        #expect(suiteOptions.agentJob == .launchdJob(label: "app.fabric.run7", root: URL(filePath: "/Volumes/Scratch/root", directoryHint: .isDirectory)))
        #expect(suiteOptions.signalNamespace == DistributedProcessSignals.namespace(root: URL(filePath: "/Volumes/Scratch/root", directoryHint: .isDirectory)))
    }

    /// Each phase maps to its own `agent_status.phase` code, the dormant reason and the serving mode folded in.
    @Test func everyPhaseHasItsOwnStoredCode() {
        // Arrange
        let phases: [AgentPhase] = [
            .launching, .dormant(.userTurnedOff), .dormant(.noAccounts), .dormant(.notTheRegisteredCopy), .running, .serving(.noAccounts),
            .serving(.onDemand), .stopping,
        ]

        // Act
        let codes = phases.map(\.code)

        // Assert
        #expect(
            codes == [
                .launching, .dormantUserTurnedOff, .dormantNoAccounts, .dormantNotTheRegisteredCopy, .running, .servingNoAccounts, .servingOnDemand,
                .stopping,
            ])
    }

    /// A serving phase is written to the status row the registrar reads under its own code (agent access 2.3), so the
    /// app reads a serving agent, not a dormant or running one.
    @Test func servingPhasesAreWrittenToTheStatusRow() async throws {
        // Arrange
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "agent-root"))
        let store = try await AgentStatusStore.open(paths, profile: .host)
        let recorder = AgentStatusRecorder(store: store, build: BuildStamp(bytes: Array(repeating: 1, count: 16)), presenter: FixedPermissionPresenter(.alertsOff))

        // Act
        _ = await recorder.record(.serving(.noAccounts))
        let noAccounts = try await store.status()
        _ = await recorder.record(.serving(.onDemand))
        let onDemand = try await store.status()

        // Assert
        guard case .reported(let first) = noAccounts, case .reported(let second) = onDemand else {
            Issue.record("no status row was written")
            return
        }
        #expect(first.phase == .known(.servingNoAccounts))
        #expect(second.phase == .known(.servingOnDemand))
    }

    /// An `x-fabric-open:` URL is relayed to its destination; any other URL opens the UI on its last state.
    @Test func openedUrlsBecomeRelayTargets() throws {
        // Arrange
        let destination = ActivationURL(.healthFix(.agent))
        let fabric = try #require(URL(string: destination.text))
        let matrix = try #require(URL(string: "matrix:r/fabric:example.org"))

        // Act
        let fabricTarget = ActivationFeed.target(of: fabric)
        let matrixTarget = ActivationFeed.target(of: matrix)

        // Assert
        #expect(fabricTarget == .url(destination))
        #expect(matrixTarget == .lastState)
    }

    /// `FABRIC_DATA_JOB=footprint` registers the fixture migration only in a suite bundle; a production bundle, or a
    /// suite bundle without the value, registers this build's migrations (none).
    @Test func onlyATestSuiteBundleRegistersTheFootprintFixtureMigration() throws {
        // Arrange
        let production = try Self.bundle(named: "ProductionJob", suite: .none)
        let suite = try Self.bundle(named: "SuiteJob", suite: "gui")
        let own = ["FABRIC_DATA_ROOT": "/Volumes/Scratch/root", "FABRIC_KEYCHAIN_RUN": "run7"]
        let environment = own.merging(["FABRIC_DATA_JOB": "footprint"]) { $1 }
        let time = ManualTimeSource().timeSource

        // Act
        let productionJob = try AgentLaunchOptions.read(bundle: production, environment: environment, time: time).dataJob
        let suiteJob = try AgentLaunchOptions.read(bundle: suite, environment: environment, time: time).dataJob
        let suiteDefault = try AgentLaunchOptions.read(bundle: suite, environment: own, time: time).dataJob

        // Assert
        #expect(productionJob == .released)
        #expect(suiteJob == .footprintFixture)
        #expect(suiteDefault == .released)
        #expect(try AgentRuntimes.migrations(for: suiteJob).identifiers == [SuiteFootprintMigration.id])
        #expect(try AgentRuntimes.migrations(for: productionJob).identifiers.isEmpty)
    }

    /// The runtime's safety pass reaches the lifecycle's stream as `safetyPassRan`, after the events already queued.
    @Test func safetyPassOfTheRuntimeReachesTheLifecycleStream() async {
        // Arrange
        let feed = AgentEventFeed()
        feed.send(.standingMayHaveChanged)

        // Act
        await feed.safetyPassRan()
        var received: [AgentEvent] = []
        for await event in feed.events {
            received.append(event)
            if received.count == 2 {
                break
            }
        }

        // Assert
        #expect(received == [.standingMayHaveChanged, .safetyPassRan])
    }

    /// A bundle folder with an `Info.plist` that carries `FabricTestSuite` when `suite` is given.
    static func bundle(named name: String, suite: String?) throws -> Bundle {
        let folder = try TestScratch.newFolder(named: name).appending(path: "\(name).app", directoryHint: .isDirectory)
        let contents = folder.appending(path: "Contents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        var info: [String: String] = ["CFBundleIdentifier": "app.fabric.test.\(name.lowercased())", "CFBundlePackageType": "APPL"]
        if let suite {
            info[AgentLaunchOptions.suiteKey] = suite
        }
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try data.write(to: contents.appending(path: "Info.plist"))
        return try #require(Bundle(url: folder))
    }
}

/// A presenter that only answers the permission.
actor FixedPermissionPresenter: NotificationPresenter {
    /// The permission.
    private let permission: PresenterAuthorization

    /// A presenter answering `permission`.
    init(_ permission: PresenterAuthorization) {
        self.permission = permission
    }

    /// The permission.
    func authorization() async -> PresenterAuthorization {
        permission
    }

    /// Never prompts.
    func requestAuthorization() async -> AuthorizationRequestOutcome {
        .notGranted
    }

    /// Nothing is delivered.
    func delivered() async throws(PresenterFailure) -> [DeliveredNotification] {
        []
    }

    /// Adds nothing.
    func add(_ request: PresenterRequest) async throws(PresenterFailure) {}

    /// Removes nothing.
    func remove(_ identifiers: [NotificationIdentifier]) async {}
}

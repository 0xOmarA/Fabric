import FabricAccount
import FabricAgentRole
import FabricCore
import FabricNotify
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// The agent's own wiring of the runtime hooks only it supplies (PN 1.2.4, 1.4): the environment `AgentRuntimes`
/// composes holds `ProcessInfo` activities around batches and passes, and reports each safety pass to the lifecycle's
/// event feed; and a process activity begins user-initiated work that lets an idle Mac sleep and ends once.
@Suite(.scratchDirectory)
struct AgentRuntimesTests {
    /// The episode environment carries the `ProcessInfo`-backed assertions and the lifecycle's feed as its safety-pass
    /// observer, not the do-nothing defaults every other role runs with.
    @Test func episodeEnvironmentHoldsProcessActivitiesAndReportsToTheLifecycleFeed() async throws {
        // Arrange
        let parts = try await AgentEpisodeFixture.parts(named: "environment", timing: .production)
        let feed = AgentEventFeed()

        // Act
        let environment = try AgentRuntimes.environment(of: parts, safetyPasses: feed)

        // Assert
        let activity = try #require(environment.activity as? ProcessActivityAssertions)
        let observer = try #require(environment.safetyPasses as? AgentEventFeed)
        #expect(activity.host === ProcessInfo.processInfo)
        #expect(observer === feed)
        #expect(environment.role == .agent)
    }

    /// A runtime `AgentRuntimes` starts runs its safety pass (every 300 ms under accelerated timing) and the pass reaches
    /// the lifecycle's stream as `safetyPassRan`, the wakeup the disk-build check rides on.
    @Test(.timeLimit(.minutes(1)))
    func safetyPassOfAStartedEpisodeReachesTheLifecycleFeed() async throws {
        // Arrange
        let parts = try await AgentEpisodeFixture.parts(named: "episode", timing: .accelerated)
        let feed = AgentEventFeed()
        let runtimes = try AgentRuntimes(parts: parts, safetyPasses: feed)

        // Act
        let handle = try await runtimes.start()
        let running = Task { await handle.run() }
        let first = await feed.events.first { _ in true }
        await handle.stop()
        await running.value

        // Assert
        #expect(first == .safetyPassRan)
    }

    /// Each activity begins with `.userInitiatedAllowingIdleSystemSleep` and the work's reason, and ends exactly once
    /// however often `end` is called.
    @Test func processActivityBeginsUserInitiatedWorkAndEndsOnce() {
        // Arrange
        let host = RecordingActivityHost()
        let assertions = ProcessActivityAssertions(host: host)

        // Act
        let batch = assertions.begin(.syncBatch)
        let pass = assertions.begin(.reconcilerPass)
        batch.end()
        batch.end()
        pass.end()
        pass.end()

        // Assert
        #expect(host.begun == [
            RecordedActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: AssertedWork.syncBatch.reason),
            RecordedActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: AssertedWork.reconcilerPass.reason),
        ])
        #expect(host.ended == [0, 1])
    }
}

/// Opens the stores of an empty agent root and the parts of one episode over them, with test adapters for the signals,
/// the system events and the presenter (a test process has no application bundle for UserNotifications).
enum AgentEpisodeFixture {
    /// Parts over a fresh root named `name`, with clocks running at `timing`.
    static func parts(named name: String, timing: AgentEpisodeTiming) async throws -> AgentEpisodeParts {
        let root = try TestScratch.newFolder(named: name)
        let bundle = try SuiteBundle.make(named: "Episode\(name.capitalized)")
        var environment = ["FABRIC_DATA_ROOT": root.path(percentEncoded: false), "FABRIC_KEYCHAIN_RUN": "agent-runtimes-\(name)"]
        if case .accelerated = timing {
            environment["FABRIC_TIMING"] = "accelerated"
        }
        let options = AgentLaunchOptions.read(bundle: bundle, environment: environment)
        let paths = try options.paths()
        let signals = SilentSignals()
        let registry = try await AccountRegistry.open(
            paths, writer: .agent, profile: .agent, signals: signals, modules: try SchemaModuleSet.registryWithDevicePreference)
        return AgentEpisodeParts(
            options: options, paths: paths, signals: signals, registry: registry, logouts: try await PendingServerLogouts.open(paths, profile: .agent),
            agentStore: try await AgentStatusStore.open(paths, profile: .agent), presenter: FixedPermissionPresenter(.alertsOff),
            systemEvents: QuietSystemEvents(), build: BuildStamp(bytes: Array(repeating: 7, count: 16)), appVersion: "test")
    }
}

/// The clocks of a fixture's episode.
enum AgentEpisodeTiming {
    /// The system clocks.
    case production
    /// The suite's accelerated clocks (`FABRIC_TIMING=accelerated`).
    case accelerated
}

/// A bundle folder whose `Info.plist` carries `FabricTestSuite`, so `AgentLaunchOptions` honours the suite environment.
enum SuiteBundle {
    /// The bundle named `name` in a fresh scratch folder.
    static func make(named name: String) throws -> Bundle {
        let folder = try TestScratch.newFolder(named: name).appending(path: "\(name).app", directoryHint: .isDirectory)
        let contents = folder.appending(path: "Contents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let info = ["CFBundleIdentifier": "app.fabric.test.\(name.lowercased())", "CFBundlePackageType": "APPL", AgentLaunchOptions.suiteKey: "unit"]
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try data.write(to: contents.appending(path: "Info.plist"))
        return try #require(Bundle(url: folder))
    }
}

/// Signals that reach no other process and never arrive.
final class SilentSignals: ProcessSignals {
    /// The stream `incoming` returns, open until the signals are released.
    private let stream: AsyncStream<ProcessSignal>
    /// Keeps `stream` open.
    private let continuation: AsyncStream<ProcessSignal>.Continuation

    /// Signals with nothing incoming.
    init() {
        (stream, continuation) = AsyncStream.makeStream(of: ProcessSignal.self)
    }

    /// Posts nowhere.
    func post(_ signal: ProcessSignal) {}

    /// Nothing ever arrives.
    func incoming() -> AsyncStream<ProcessSignal> {
        stream
    }
}

/// System events that never come.
final class QuietSystemEvents: SystemEvents {
    /// The stream `events` returns, open until the source is released.
    private let stream: AsyncStream<SystemEvent>
    /// Keeps `stream` open.
    private let continuation: AsyncStream<SystemEvent>.Continuation

    /// A source with no events.
    init() {
        (stream, continuation) = AsyncStream.makeStream(of: SystemEvent.self)
    }

    /// No event ever arrives.
    func events() -> AsyncStream<SystemEvent> {
        stream
    }
}

/// Records each activity begun and the index of each one ended, in order.
final class RecordingActivityHost: ProcessActivityHost {
    /// The activities begun, and the indices of the ones ended.
    private let record = Mutex(ActivityRecord())

    /// Every activity begun, in order.
    var begun: [RecordedActivity] {
        record.withLock { $0.begun }
    }

    /// The index, in `begun`, of each `endActivity` call, in order.
    var ended: [Int] {
        record.withLock { $0.ended }
    }

    /// Records the activity; its token is its index.
    func beginActivity(options: ProcessInfo.ActivityOptions, reason: String) -> any NSObjectProtocol {
        record.withLock { record in
            record.begun.append(RecordedActivity(options: options, reason: reason))
            return NSNumber(value: record.begun.count - 1)
        }
    }

    /// Records the end of the activity the token names.
    func endActivity(_ activity: any NSObjectProtocol) {
        guard let index = activity as? NSNumber else {
            return
        }
        record.withLock { $0.ended.append(index.intValue) }
    }
}

/// What a recording host saw.
struct ActivityRecord {
    /// The activities begun.
    var begun: [RecordedActivity] = []
    /// The indices of the activities ended.
    var ended: [Int] = []
}

/// One activity a recording host began.
struct RecordedActivity: Equatable {
    /// Its options.
    let options: ProcessInfo.ActivityOptions
    /// Its reason.
    let reason: String
}

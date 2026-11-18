import AppKit
import FabricAccount
import FabricAgentAccess
@testable import FabricAgentRole
import FabricCore
import FabricNotify
import FabricPlatform
import FabricRuntime
import FabricSearch
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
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
        let parts = try await AgentEpisodeFixture.parts(named: "environment", time: ManualTimeSource().timeSource)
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

    /// The episode environment's arrival-journal switch reads the registry's grant rows (agent access 8.2): an account a
    /// grant row names records and another does not, so the agent's owner journals a granted account from its
    /// acquisition on.
    @Test func episodeEnvironmentSwitchesTheArrivalJournalFromTheRegistrysGrantRows() async throws {
        // Arrange
        let parts = try await AgentEpisodeFixture.parts(named: "grant-presence", time: ManualTimeSource().timeSource)
        let granted = try AccountKey("11111111111111111111111111111111")
        let other = try AccountKey("22222222222222222222222222222222")
        try await GrantRows.write(naming: granted, under: parts.paths)

        // Act
        let environment = try AgentRuntimes.environment(of: parts, safetyPasses: AgentEventFeed())
        let grantedJournal = await environment.grantPresence.journal(for: granted)
        let otherJournal = await environment.grantPresence.journal(for: other)

        // Assert
        #expect(grantedJournal == .recording)
        #expect(otherJournal == .off)
    }

    /// The episode environment's message search is the engine the launch options read, once, so the agent's tool for
    /// programs asks the engine the app's window asks; with the search file chosen the search file's engine is linked,
    /// so each account has an owner of its file; with nothing chosen it is the engine production ships, and no account
    /// has one.
    @Test func episodeEnvironmentSearchesWithTheEngineTheLaunchRead() async throws {
        // Arrange
        let chosen = try await AgentEpisodeFixture.parts(named: "search-chosen", time: ManualTimeSource().timeSource, searchEngine: .searchFile)
        let unchosen = try await AgentEpisodeFixture.parts(named: "search-unchosen", time: ManualTimeSource().timeSource)
        let account = try AccountKey("33333333333333333333333333333333")
        let user = try UserId("@searcher:fabric.test")

        // Act
        let chosenEnvironment = try AgentRuntimes.environment(of: chosen, safetyPasses: AgentEventFeed())
        let unchosenEnvironment = try AgentRuntimes.environment(of: unchosen, safetyPasses: AgentEventFeed())

        // Assert
        #expect(chosenEnvironment.search.choice == .searchFile)
        #expect(unchosenEnvironment.search.choice == SearchEngineChoice.shipped)
        #expect(chosenEnvironment.search.owner(account: account, user: user) != nil)
        #expect(unchosenEnvironment.search.owner(account: account, user: user) == nil)
    }

    /// The agent's launchd job is given the app's search switch, so a test copy's agent answers with the engine its app
    /// answers with.
    @Test func agentJobIsGivenTheSearchSwitch() {
        // Arrange
        let switchVariable = SearchEngineChoice.variable

        // Act
        let forwarded = LaunchdJobRegistration.forwardedVariables

        // Assert
        #expect(LaunchdJobRegistration.searchEngineVariable == switchVariable)
        #expect(forwarded.contains(switchVariable))
    }

    /// A runtime `AgentRuntimes` starts runs its safety pass on the role's clocks (`AgentLaunchOptions.time`) once 5
    /// minutes of awake time have passed, and the pass reaches the lifecycle's stream as `safetyPassRan`, the wakeup the
    /// disk-build check rides on: nothing a nanosecond before the interval, exactly one event at it.
    @Test func safetyPassOfAStartedEpisodeReachesTheLifecycleFeed() async throws {
        // Arrange
        let time = ManualTimeSource()
        let parts = try await AgentEpisodeFixture.parts(named: "episode", time: time.timeSource)
        let feed = AgentEventFeed()
        let heard = HeardEvents()
        let runtimes = try AgentRuntimes(parts: parts, safetyPasses: feed)
        let handle = try await runtimes.start()
        let running = time.activity.root("test.episode") { await handle.run() }
        let reading = time.activity.root("test.lifecycleFeed") {
            for await event in feed.events {
                heard.append(event)
            }
        }
        await time.settle()

        // Act
        await time.advance(by: ProcessRuntime.safetyInterval - .nanoseconds(1))
        let beforeInterval = heard.events
        await time.advance(by: .nanoseconds(1))
        let atInterval = heard.events
        await handle.stop()
        await running.value
        reading.cancel()
        await reading.value

        // Assert
        #expect(beforeInterval.isEmpty)
        #expect(atInterval == [.safetyPassRan])
    }

    /// Handover rounds still complete with agent access composed beside the lifecycle (2.1; the S-IDLE-RESIDUE lease
    /// of `Sources/FabricAgentRole/`): with agent access's account relays running over the runtimes' `ProcessAccess`
    /// as the process-long `agent.access` task does, five episodes in a row each start, run and stop, `ProcessAccess`
    /// follows each and reads idle after it, and every episode reads the process's one homeserver clock book, so no
    /// episode leaves a book or an estimate behind for agent access to read.
    @Test func episodesStartAndStopWithAgentAccessRelaysRunningAndShareOneClockBook() async throws {
        // Arrange
        let time = ManualTimeSource()
        let parts = try await AgentEpisodeFixture.parts(named: "handover", time: time.timeSource)
        let runtimes = try AgentRuntimes(parts: parts, safetyPasses: AgentEventFeed())
        let relays = AccountChangeRelays()
        let relaying = time.activity.root("test.access.relays") { await relays.run(access: runtimes.accounts, activity: time.activity) { _ in } }
        await time.settle()

        // Act
        var rounds: [EpisodeRound] = []
        for _ in 0..<5 {
            let handle = try await runtimes.start()
            let running = time.activity.root("test.episode") { await handle.run() }
            await time.settle()
            let runningDuring = await runtimes.accounts.episodeRunning
            let sharedBook = runtimes.accounts.serverClocks === parts.serverClocks
            await handle.stop()
            await running.value
            await time.settle()
            let runningAfter = await runtimes.accounts.episodeRunning
            rounds.append(EpisodeRound(running: runningDuring && !runningAfter, sharedBook: sharedBook))
        }
        relaying.cancel()
        await relaying.value

        // Assert
        #expect(rounds == Array(repeating: EpisodeRound(running: true, sharedBook: true), count: 5))
    }

    /// The Mac's wake reaches the background part (L-5): the agent's own source of system events, `WorkspaceSystemEvents`
    /// as the agent's production system makes it, observes a workspace center in a process with no `NSApplication`
    /// whose test thread runs no run loop, as the agent's main thread runs only `CFRunLoopRun()`. `didWakeNotification`
    /// posted there reaches a running episode's process conditions as `.wake`, the event every loop that paces itself
    /// follows (the send queue, sync, the bootstrap, the job drain). What only a real sleep proves is that macOS posts
    /// the notification to the agent at all; that is the lead's check on the real app.
    @Test func aWakePostedOnTheWorkspaceCenterReachesARunningEpisodesConditions() async throws {
        // Arrange
        let time = ManualTimeSource()
        let suffix = UUID().uuidString
        let sources = SystemEventSources(
            workspace: NotificationCenter(), distributed: .default(), screenLocked: Notification.Name("app.fabric.test.locked." + suffix),
            screenUnlocked: Notification.Name("app.fabric.test.unlocked." + suffix))
        let events = WorkspaceSystemEvents(sources: sources)
        let parts = try await AgentEpisodeFixture.parts(named: "wake", time: time.timeSource, systemEvents: events)
        let runtimes = try AgentRuntimes(parts: parts, safetyPasses: AgentEventFeed())
        let handle = try #require(try await runtimes.start() as? ProcessRuntimeHandle)
        let conditions = handle.runtime.conditions.subscribe()
        let running = time.activity.root("test.episode") { await handle.run() }
        await time.settle()

        // Act
        sources.workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        var heard: WorkConditionEvent?
        for await event in conditions where event == .wake {
            heard = event
            break
        }
        await handle.stop()
        await running.value

        // Assert
        #expect(heard == .wake)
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
    /// Parts over a fresh root named `name` (its own data root and Keychain namespace), with every clock on `time`.
    static func parts(
        named name: String, time: TimeSource, systemEvents: any SystemEvents = QuietSystemEvents(), searchEngine: SearchEngineChoice = .shipped
    ) async throws -> AgentEpisodeParts {
        let root = try TestScratch.newFolder(named: name)
        let options = AgentLaunchOptions(
            time: time, root: .folder(root), keychain: .testRun("agent-runtimes-\(name)"), dataJob: .released, searchEngine: searchEngine)
        let paths = try options.paths()
        let signals = SilentSignals()
        let registry = try await AccountRegistry.open(
            paths, writer: .agent, profile: .agent, signals: signals, modules: try SchemaModuleSet.registryWithDevicePreference)
        return AgentEpisodeParts(
            options: options, paths: paths, signals: signals, registry: registry, logouts: try await PendingServerLogouts.open(paths, profile: .agent),
            agentStore: try await AgentStatusStore.open(paths, profile: .agent), presenter: FixedPermissionPresenter(.alertsOff),
            systemEvents: systemEvents, build: BuildStamp(bytes: Array(repeating: 7, count: 16)), appVersion: "test")
    }
}

/// The lifecycle events a reader of the feed heard, in order.
final class HeardEvents: Sendable {
    /// The events so far.
    private let heard = Mutex<[AgentEvent]>([])

    /// The events heard so far, in order.
    var events: [AgentEvent] {
        heard.withLock { $0 }
    }

    /// Records `event`.
    func append(_ event: AgentEvent) {
        heard.withLock { $0.append(event) }
    }
}

/// Signals that reach no other process and never arrive.
final class SilentSignals: ProcessSignals {
    /// The subscriptions `incoming` hands out, open until the signals are released.
    private let streams = TrackedFanOut<ProcessSignal>(buffering: .unbounded)

    /// Signals with nothing incoming.
    init() {}

    /// Posts nowhere.
    func post(_ signal: ProcessSignal) {}

    /// Nothing ever arrives.
    func incoming() -> TrackedStream<ProcessSignal> {
        streams.subscribe()
    }
}

/// System events that never come.
final class QuietSystemEvents: SystemEvents {
    /// The stream `events` returns, open until the source is released.
    private let stream: TrackedStream<SystemEvent>
    /// Keeps `stream` open.
    private let continuation: TrackedStream<SystemEvent>.Continuation

    /// A source with no events.
    init() {
        let pair = TrackedStream<SystemEvent>.makeStream()
        stream = pair.stream
        continuation = pair.continuation
    }

    /// No event ever arrives.
    func events() -> TrackedStream<SystemEvent> {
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

/// What one handover round showed: the episode ran and then ended, and it read the process's clock book.
private struct EpisodeRound: Equatable {
    /// `ProcessAccess` read the episode running while it ran and idle after it stopped.
    let running: Bool
    /// The episode's environment read the parts' book.
    let sharedBook: Bool
}

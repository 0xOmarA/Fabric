import FabricAPI
import FabricAccount
import FabricCore
import FabricNet
@testable import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import Testing

/// The server facts refresh as the production owner composes it in each role (ES 1.2.5, backbone 9.1): the process
/// runtime's owner refreshes when it acquires the account, measures the schedule in awake time on the environment's
/// suspending clock, and keeps the 6-hour timer only in the app; the agent keeps no timer, so an idle agent makes no
/// request but its long poll.
@Suite(.serialized, .scratchDirectory, .timeLimit(.minutes(1)))
struct ServerFactsOwnerTests {
    /// The app's owner records the facts it fetched on acquisition, arms its timer on the awake clock 6 hours ahead,
    /// and once 6 hours of awake time passed fetches `/versions` again and records what changed.
    @Test func appOwnerRefreshesTheFactsAgainAfterSixHoursOfAwakeTime() async throws {
        // Arrange
        let awake = ManualClock()
        let continuous = ManualClock()
        let unit = try await RuntimeUnit.make(
            role: .app, suspending: awake, continuous: continuous, serverFacts: .answering(first: ["v1.5"], later: ["v1.5", "v1.11"]))
        let account = try await unit.signIn()
        let runtime = try unit.processRuntime()
        let recorder = OwnershipRecorder(runtime.coordinator, account: account.key)
        let running = Task { await runtime.run() }
        await recorder.waitForOwning()
        let owner = try #require(await runtime.coordinator.runtime(of: account.key))
        let acquired = try await Self.facts(of: owner, implying: .legacy)
        let timer = await Self.firstSleep(ahead: ServerFactsSchedule.appPeriod, on: awake, or: continuous)

        // Act
        awake.advance(by: ServerFactsSchedule.appPeriod)
        continuous.advance(by: ServerFactsSchedule.appPeriod)
        let refreshed = try await Self.facts(of: owner, implying: .authenticated)
        let requests = unit.server.versionRequests
        await runtime.quit(.terminating)
        await running.value

        // Assert
        #expect(acquired.versions.map(\.versions) == .known(["v1.5"]))
        #expect(timer == .awake)
        #expect(refreshed.versions.map(\.versions) == .known(["v1.5", "v1.11"]))
        #expect(requests == 2)
    }

    /// The agent's owner records the facts it fetched on acquisition and then keeps no timer: 6 hours of awake time
    /// pass (the safety pass runs on them) without a second `/versions` request, and neither clock was ever asked for a
    /// sleep 6 hours ahead. A timer armed after the acquisition refresh would have asked for one: before the clocks
    /// moved, or, armed after they moved, once it fired at once and armed itself again.
    @Test func agentOwnerRefreshesTheFactsOnceAndKeepsNoTimer() async throws {
        // Arrange
        let awake = ManualClock()
        let continuous = ManualClock()
        let passes = CountingSafetyPasses()
        let unit = try await RuntimeUnit.make(
            role: .agent, suspending: awake, continuous: continuous, safetyPasses: passes,
            serverFacts: .answering(first: ["v1.5"], later: ["v1.5", "v1.11"]))
        let account = try await unit.signIn()
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        let runtime = try unit.processRuntime()
        let recorder = OwnershipRecorder(runtime.coordinator, account: account.key)
        let running = Task { await runtime.run() }
        await recorder.waitForOwning()
        let owner = try #require(await runtime.coordinator.runtime(of: account.key))
        let acquired = try await Self.facts(of: owner, implying: .legacy)

        // Act
        awake.advance(by: ServerFactsSchedule.appPeriod)
        continuous.advance(by: ServerFactsSchedule.appPeriod)
        await passes.waitFor(1)
        await runtime.quit(.terminating)
        await running.value
        let requests = unit.server.versionRequests
        let timers = (awake.sleepLeads + continuous.sleepLeads).filter { $0 == ServerFactsSchedule.appPeriod }

        // Assert
        #expect(acquired.versions.map(\.versions) == .known(["v1.5"]))
        #expect(requests == 1)
        #expect(timers.isEmpty)
    }

    /// The facts `owner` recorded, once their `/versions` implies `generation`; waits on the owner's feed for the
    /// `serverFacts` commits until then.
    static func facts(of owner: AccountRuntime, implying generation: MediaEndpointGeneration) async throws -> ServerFacts {
        let parts = await owner.owner
        let subscription = parts.feed.subscribe([.serverFacts])
        var wakeups = subscription.wakeups.makeAsyncIterator()
        while true {
            try Task.checkCancellation()
            let stored = try await parts.readers.read { snapshot throws(StoreFailure) in try ServerFactsRecord.read(in: snapshot) }.value
            if case .recorded(let facts) = stored, stored.mediaEndpointGeneration == generation {
                return facts
            }
            _ = await wakeups.next()
            _ = subscription.drain()
        }
    }

    /// Which of the two clocks was first asked for a sleep `lead` ahead.
    static func firstSleep(ahead lead: Duration, on awake: ManualClock, or continuous: ManualClock) async -> SleepingClock {
        await withTaskGroup(of: SleepingClock.self) { group in
            group.addTask {
                await awake.waitForSleep(ahead: lead)
                return .awake
            }
            group.addTask {
                await continuous.waitForSleep(ahead: lead)
                return .continuous
            }
            let first = await group.next() ?? .neither
            group.cancelAll()
            return first
        }
    }
}

/// The clock a timer slept on.
enum SleepingClock: Sendable, Equatable {
    /// The suspending clock: awake time.
    case awake
    /// The continuous clock: time including machine sleep.
    case continuous
    /// Neither, because the wait was cancelled.
    case neither
}

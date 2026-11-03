import FabricAPI
import FabricAccount
import FabricCore
import FabricNet
@testable import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// The server facts refresh as the production owner composes it in each role (ES 1.2.5, backbone 9.1): the process
/// runtime's owner refreshes when it acquires the account, measures the schedule in awake time on the environment's
/// suspending clock, and keeps the 6-hour timer only in the app; the agent keeps no timer, so an idle agent makes no
/// request but its long poll. Both clocks are one manual source: the timer is read from the source's sleepers, and six
/// hours pass in one `advance`.
@Suite(.scratchDirectory)
struct ServerFactsOwnerTests {
    /// The app's owner records the facts it fetched on acquisition, arms its timer on the awake clock 6 hours ahead,
    /// and once 6 hours of awake time passed fetches `/versions` again and records what changed.
    @Test func theAppsOwnerFetchesTheFactsAgainAfterSixHoursAwake() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(
            role: .app, time: time.timeSource, serverFacts: .answering(first: ["v1.5"], later: ["v1.5", "v1.11"]))
        let account = try await unit.signIn()
        let runtime = try unit.processRuntime()
        let recorder = OwnershipRecorder(runtime.coordinator, account: account.key)
        let running = time.activity.root("test.runtime") { await runtime.run() }
        await recorder.waitForOwning()
        let owner = try #require(await runtime.coordinator.runtime(of: account.key))
        let acquired = try await Self.facts(of: owner, implying: .legacy)
        await time.settle()
        let timers = Self.sleepers(ahead: ServerFactsSchedule.appPeriod, in: time)

        // Act
        await time.advance(by: ServerFactsSchedule.appPeriod)
        let refreshed = try await Self.facts(of: owner, implying: .authenticated)
        let requests = unit.server.versionRequests
        await runtime.quit(.terminating)
        await running.value

        // Assert
        #expect(acquired.versions.map(\.versions) == .known(["v1.5"]))
        #expect(timers.map(\.clock) == [.suspending])
        #expect(refreshed.versions.map(\.versions) == .known(["v1.5", "v1.11"]))
        #expect(requests == 2)
    }

    /// The agent's owner records the facts it fetched on acquisition and then keeps no timer: 6 hours of awake time
    /// pass (the safety pass runs on them) without a second `/versions` request, and neither clock holds a sleeper 6
    /// hours ahead, neither once the acquisition's refresh committed nor once the hours passed. A timer armed after the
    /// acquisition refresh would sleep 6 hours ahead from then on, armed again each time it fired.
    @Test func theAgentsOwnerFetchesTheFactsOnceAndArmsNoTimer() async throws {
        // Arrange
        let time = ManualTimeSource()
        let passes = CountingSafetyPasses()
        let unit = try await RuntimeUnit.make(
            role: .agent, time: time.timeSource, safetyPasses: passes, serverFacts: .answering(first: ["v1.5"], later: ["v1.5", "v1.11"]))
        let account = try await unit.signIn()
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        let runtime = try unit.processRuntime()
        let recorder = OwnershipRecorder(runtime.coordinator, account: account.key)
        let running = time.activity.root("test.runtime") { await runtime.run() }
        await recorder.waitForOwning()
        let owner = try #require(await runtime.coordinator.runtime(of: account.key))
        let acquired = try await Self.facts(of: owner, implying: .legacy)
        await time.settle()
        let timersAfterAcquisition = Self.sleepers(ahead: ServerFactsSchedule.appPeriod, in: time)

        // Act
        await time.advance(by: ServerFactsSchedule.appPeriod)
        await passes.waitFor(1)
        let timersAfterTheHours = Self.sleepers(ahead: ServerFactsSchedule.appPeriod, in: time)
        await runtime.quit(.terminating)
        await running.value
        let requests = unit.server.versionRequests

        // Assert
        #expect(acquired.versions.map(\.versions) == .known(["v1.5"]))
        #expect(requests == 1)
        #expect(timersAfterAcquisition.isEmpty)
        #expect(timersAfterTheHours.isEmpty)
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

    /// The sleepers of `time` whose deadline is exactly `lead` ahead of their clock's position now: a timer armed for
    /// `lead` that has not moved since.
    static func sleepers(ahead lead: Duration, in time: ManualTimeSource) -> [SleeperInfo] {
        time.sleepers.filter { $0.deadline - time.clock(of: $0.clock).now.offset == lead }
    }
}

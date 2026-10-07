import FabricCore
import FabricRuntime
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The soaks of the bundled agent role (PN-S28, PN-S28b; backbone 9.1): the shipped executable in its agent role,
/// started by launchd, with the real `UserNotificationPresenter`, `AgentRole`'s run loop and its autorelease pools,
/// handing the account over to an app-role host and back again and again.
///
/// They run in the `gui` suite only (`scripts/test.sh gui --opt-in`, hours long, the owner at the Mac). The scale can be
/// lowered for a trial run with `FABRIC_SOAK_MINUTES` and `FABRIC_SOAK_EVENTS`; the budgets apply to the full scale.
@Suite(.scratchDirectory, .serialized, .timeLimit(.minutes(600)), .enabled(if: GuiSuite.isOptedIn))
struct AgentSoakGuiTests {
    /// PN-S28b `agentIdleSoakHasNoTimeDrivenGrowth`: under accelerated timing (the safety pass every 300 ms) the agent
    /// owns one account for two hours of real time with no events, handing it to an app-role host and back every two
    /// minutes; its footprint, sampled every minute, stays under 40 MB, and the least-squares growth over the last hour
    /// stays under 1 MB per hour. Weaker oracle: the bundled agent observes the Mac's real sleep, wake and path events,
    /// which a test cannot inject, so the soak's sleep, wake and path changes of PN 4.2 are not part of this run
    /// (PN-S28c covers them under `FabricHost`).
    @Test func agentIdleSoakHasNoTimeDrivenGrowth() async throws {
        // Arrange
        let minutes = SoakScale.minutes
        let megabyte = 1_024.0 * 1_024.0

        // Act
        let samples = try await BundledAgentScenario.with(environment: ["FABRIC_TIMING": "accelerated"], keepAlive: true) { context in
            var samples: [FootprintSample] = []
            let start = ContinuousClock.now
            for minute in 0..<minutes {
                if minute % 2 == 1 {
                    let app = try await context.scenario.launch(.app)
                    _ = try await app.waitForOwning(context.account.key)
                    try await app.quit()
                    try await context.waitUntilOwning()
                }
                let pid = try await context.root.waitForPhase(.running, build: context.bundle.build)
                samples.append(FootprintSample(at: start.duration(to: ContinuousClock.now), bytes: try AgentFootprint.measure(pid).bytes))
                try await Task.sleep(until: start + .seconds(60 * (minute + 1)), clock: .continuous)
            }
            return samples
        }

        // Assert
        let lastHour = samples.suffix(max(samples.count / 2, 2))
        #expect(samples.count == minutes)
        #expect(samples.allSatisfy { Double($0.bytes) < 40 * megabyte })
        #expect(FootprintSample.slopePerHour(Array(lastHour)) < megabyte)
    }

    /// PN-S28 `agentStaysWithinBudgetsOverAMillionEventsAndTwoHundredHandovers`: a million events from nio in 1,000
    /// rooms, a handover to an app-role host and back every 5,000 events, and one catch-up of 50 MB; the footprint,
    /// sampled after every handover, stays under 40 MB, and the least-squares slope over the second half stays under 1 MB
    /// per 100,000 events.
    @Test func agentStaysWithinBudgetsOverAMillionEventsAndTwoHundredHandovers() async throws {
        // Arrange
        let events = SoakScale.events
        let perHandover = 5_000
        let megabyte = 1_024.0 * 1_024.0

        // Act
        let samples = try await BundledAgentScenario.with(keepAlive: true) { context in
            let creator = try await context.scenario.instance.registerUser(prefix: "soak")
            let rooms = try await CatchUpRooms.create(min(1_000, max(events / perHandover, 1)), scenario: context.scenario, creator: creator, user: context.account.user)
            var samples: [FootprintSample] = []
            var sent = 0
            while sent < events {
                let batch = min(perHandover, events - sent)
                try await CatchUpRooms.send(max(batch / rooms.count, 1), to: rooms, scenario: context.scenario, creator: creator)
                sent += batch
                try await context.waitUntilCaughtUp()
                let app = try await context.scenario.launch(.app)
                _ = try await app.waitForOwning(context.account.key)
                if sent == events / 2 {
                    try await CatchUpRooms.fillState(rooms.first, scenario: context.scenario, creator: creator)
                }
                try await app.quit()
                try await context.waitUntilOwning()
                try await context.waitUntilCaughtUp()
                let pid = try await context.root.waitForPhase(.running, build: context.bundle.build)
                samples.append(FootprintSample(at: .seconds(sent), bytes: try AgentFootprint.measure(pid).bytes))
            }
            return samples
        }

        // Assert
        let secondHalf = samples.suffix(max(samples.count / 2, 2))
        #expect(samples.allSatisfy { Double($0.bytes) < 40 * megabyte })
        #expect(FootprintSample.slopePerHour(Array(secondHalf)) / 3_600 * 100_000 < megabyte)
    }
}

/// The scale of the soaks: the full scale of PN 4.2 unless lowered for a trial run.
enum SoakScale {
    /// Minutes of the idle soak (120).
    static var minutes: Int {
        ProcessInfo.processInfo.environment["FABRIC_SOAK_MINUTES"].flatMap(Int.init) ?? 120
    }

    /// Events of the event soak (1,000,000).
    static var events: Int {
        ProcessInfo.processInfo.environment["FABRIC_SOAK_EVENTS"].flatMap(Int.init) ?? 1_000_000
    }
}

/// One footprint sample against a running measure (time, or for the event soak the events sent, written as seconds).
struct FootprintSample: Sendable {
    /// Where on the measure the sample was taken.
    let at: Duration
    /// The footprint in bytes.
    let bytes: Int64

    /// The least-squares slope of `samples` in bytes per hour of the measure.
    static func slopePerHour(_ samples: [FootprintSample]) -> Double {
        let points = samples.map { (Double($0.at.components.seconds) / 3_600, Double($0.bytes)) }
        let count = Double(points.count)
        let meanX = points.map(\.0).reduce(0, +) / count
        let meanY = points.map(\.1).reduce(0, +) / count
        let numerator = points.reduce(0) { $0 + ($1.0 - meanX) * ($1.1 - meanY) }
        let denominator = points.reduce(0) { $0 + ($1.0 - meanX) * ($1.0 - meanX) }
        return denominator > 0 ? numerator / denominator : 0
    }
}

/// The 50 MB catch-up of PN-S28.
extension CatchUpRooms {
    /// Grows `room`'s state by about 50 MB, so the next `/sync` after a handover carries a response of that size.
    static func fillState(_ room: RoomId?, scenario: SystemScenario, creator: TestAccount) async throws {
        guard let room else {
            return
        }
        try await scenario.fillState(of: room, by: creator, count: 5_000, size: 10_000)
    }
}

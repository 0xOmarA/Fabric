import FabricAPI
import FabricCore
import FabricJSON
import FabricNet
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// Deadlines and network epochs on the wire (C52, C82; attacks R1-P1, R1-P11, R2-PERFORMANCE-03,
/// R3-PERFORMANCE-01): the real coordinator talks to tuwunel through the fault proxy, which withholds,
/// black-holes and throttles answers; the test plays the sync engine, reissuing at once whenever the
/// coordinator reports `networkChanged`.
@Suite(.scratchDirectory)
struct EpochIntegrationTests {
    /// A long poll stuck on a stale connection (black-holed, never reset) is cancelled by a wake and its
    /// reissue reaches the server within one second.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(2)))
    func wakeCancelsBlackHoledLongPollAndReissuesWithinOneSecond() async throws {
        try await NetFixture.with(variant: InstanceVariant(suite: "net-wake")) { fixture in
            // Arrange
            let since = try await Self.initialSync(fixture)
            try await fixture.proxy.addRule(ProxyMatch(path: "^/_matrix/client/v3/sync$", since: .present), .blackHole, times: 1)
            async let stuck = netOutcome { () throws(NetworkFailure) in
                try await fixture.coordinator.send(
                    Sync(since: since, serverTimeout: .seconds(30), profile: .longPoll(serverTimeout: .seconds(30), attempt: 0)),
                    scope: fixture.scope, options: fixture.options())
            }
            try await eventually("the proxy swallows the long poll") { try await fixture.proxy.pending().blackHoles == 1 }

            // Act
            let wokeAt = ContinuousClock.now
            try await fixture.observe(.wake)
            let stuckFailure = await stuck.networkFailure
            async let reissued = netOutcome { () throws(NetworkFailure) in
                try await fixture.coordinator.send(
                    Sync(since: since, serverTimeout: .zero, profile: .longPoll(serverTimeout: .zero, attempt: 0)),
                    scope: fixture.scope, options: fixture.options())
            }
            try await eventually("the reissued long poll reaches the server") { try await fixture.syncContinuations() == 2 }
            let elapsed = ContinuousClock.now - wokeAt
            let answer = await reissued

            // Assert
            #expect(stuckFailure == .connectivity(.networkChanged))
            #expect(elapsed < .seconds(1))
            #expect(answer.networkFailure == nil)
        }
    }

    /// A computed `/sync` (`timeout=0`) whose first byte the server takes 90 s to produce is never cut: its
    /// first-byte deadline is 120 s, and it completes as one request (attack R1-P1).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(2)))
    func computedRequestSurvivesNinetySecondFirstByte() async throws {
        try await NetFixture.with(variant: InstanceVariant(suite: "net-computed"), proxyClock: .virtual) { fixture in
            // Arrange
            try await fixture.proxy.addRule(
                ProxyMatch(path: "^/_matrix/client/v3/sync$", since: .absent, query: ["timeout": "0"]), .delay(.seconds(90), at: .firstByte), times: 1)
            async let catchUp = netOutcome { () throws(NetworkFailure) in
                try await fixture.coordinator.send(Sync(serverTimeout: .zero, profile: .computed(attempt: 0)), scope: fixture.scope, options: fixture.options())
            }
            try await eventually("the proxy withholds the first byte") { try await fixture.proxy.pending().waitingMilliseconds.count == 1 }

            // Act
            for _ in 0..<18 {
                try await fixture.proxy.advanceClock(by: .seconds(5))
                try await fixture.advance(by: .seconds(5), step: .seconds(1))
            }
            let answer = await catchUp
            let initialSyncs = try await fixture.proxy.counters().sync(token: fixture.alice.accessToken, since: .absent)?.total

            // Assert
            #expect(answer.networkFailure == nil)
            #expect((try? answer.get()).map { (try? nextBatch(of: $0.value)) != nil } == true)
            #expect(initialSyncs == 1)
        }
    }

    /// A computed `/sync` still waiting for its first byte when the primary interface changes 15 s in is
    /// cancelled at the epoch (2 s later) and reissued on a new connection within one second; the proxy sees
    /// two continuations and the second answer is applied (attack R3-PERFORMANCE-01).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(2)))
    func interfaceChangeReissuesByteLessComputedRequestAtOnce() async throws {
        try await NetFixture.with(variant: InstanceVariant(suite: "net-interface"), proxyClock: .virtual) { fixture in
            // Arrange
            let since = try await Self.initialSync(fixture)
            try await fixture.observe(.pathSatisfied(PrimaryInterface(name: "en0")))
            try await fixture.proxy.addRule(
                ProxyMatch(path: "^/_matrix/client/v3/sync$", since: .present, query: ["timeout": "0"]), .delay(.seconds(90), at: .firstByte), times: 1)
            async let computing = netOutcome { () throws(NetworkFailure) in
                try await fixture.coordinator.send(Sync(since: since, serverTimeout: .zero, profile: .computed(attempt: 0)), scope: fixture.scope, options: fixture.options())
            }
            try await eventually("the proxy withholds the first byte") { try await fixture.proxy.pending().waitingMilliseconds.count == 1 }
            try await fixture.proxy.advanceClock(by: .seconds(15))
            try await fixture.advance(by: .seconds(15), step: .seconds(1))

            // Act
            try await fixture.observe(.pathSatisfied(PrimaryInterface(name: "en7")))
            try await fixture.advance(by: .seconds(2), step: .milliseconds(100))
            let epochAt = ContinuousClock.now
            let cancelled = await computing.networkFailure
            let reissued = await netOutcome { () throws(NetworkFailure) in
                try await fixture.coordinator.send(Sync(since: since, serverTimeout: .zero, profile: .computed(attempt: 0)), scope: fixture.scope, options: fixture.options())
            }
            let elapsed = ContinuousClock.now - epochAt

            // Assert
            #expect(cancelled == .connectivity(.networkChanged))
            #expect(elapsed < .seconds(1))
            #expect(try await fixture.syncContinuations() == 2)
            #expect((try? reissued.get()).map { (try? nextBatch(of: $0.value)) != nil } == true)
            #expect(await fixture.coordinator.currentEpoch.value == 1)
        }
    }

    /// A computed `/sync` issued before the Mac slept, black-holed by a connection that died meanwhile, is
    /// cancelled at the wake and reissued within one second (attack R2-PERFORMANCE-03).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(2)))
    func wakeCancelsComputedRequestIssuedBeforeSleep() async throws {
        try await NetFixture.with(variant: InstanceVariant(suite: "net-sleep")) { fixture in
            // Arrange
            let since = try await Self.initialSync(fixture)
            try await fixture.proxy.addRule(ProxyMatch(path: "^/_matrix/client/v3/sync$", since: .present), .blackHole, times: 1)
            async let beforeSleep = netOutcome { () throws(NetworkFailure) in
                try await fixture.coordinator.send(Sync(since: since, serverTimeout: .zero, profile: .computed(attempt: 0)), scope: fixture.scope, options: fixture.options())
            }
            try await eventually("the proxy swallows the computed request") { try await fixture.proxy.pending().blackHoles == 1 }

            // Act
            await fixture.clocks.sleepMachine(for: .seconds(40))
            let wokeAt = ContinuousClock.now
            try await fixture.observe(.wake)
            let cancelled = await beforeSleep.networkFailure
            let reissued = await netOutcome { () throws(NetworkFailure) in
                try await fixture.coordinator.send(Sync(since: since, serverTimeout: .zero, profile: .computed(attempt: 0)), scope: fixture.scope, options: fixture.options())
            }
            let elapsed = ContinuousClock.now - wokeAt

            // Assert
            #expect(cancelled == .connectivity(.networkChanged))
            #expect(elapsed < .seconds(1))
            #expect(reissued.networkFailure == nil)
            #expect(try await fixture.syncContinuations() == 2)
        }
    }

    /// An initial `/sync` and its `next_batch`.
    static func initialSync(_ fixture: NetFixture) async throws -> SyncToken {
        let answer = await netOutcome { () throws(NetworkFailure) in
            try await fixture.coordinator.send(Sync(serverTimeout: .zero, profile: .computed(attempt: 0)), scope: fixture.scope, options: fixture.options())
        }
        switch answer {
        case .success(let received): return try nextBatch(of: received.value)
        case .failure(let failure): throw NetTestFailure.unexpected(failure)
        }
    }
}

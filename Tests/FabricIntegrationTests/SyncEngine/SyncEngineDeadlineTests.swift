import FabricAPI
import FabricCore
import FabricJSON
import FabricNet
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// Deadlines, epochs and rejected positions as the sync engine meets them on the wire (DC 6.3 steps 3 and 5 and the
/// failure table; C52; attacks R1-P1, R1-P2, R2-PERFORMANCE-01, R3-PERFORMANCE-01). The engine runs on the real
/// coordinator, which reaches tuwunel through the fault proxy; the engine and the coordinator share the fixture's
/// test clocks, so a 90 s first byte or a 45 s deadline takes no wall time. The oracle is the proxy's own log and
/// counters and the requests the engine built (`SyncRecordingSender`).
@Suite(.scratchDirectory)
struct SyncEngineDeadlineTests {
    /// A long poll black-holed until its first-byte deadline (30 s + 15 s) is repeated from the same position as a
    /// long poll with the next attempt's deadline (30 s + 120 s), never as a computed request.
    ///
    /// The engine runs as tracked work of the fixture's clocks, so each step of the 46 s advance returns only once the
    /// engine has parked again: the repeat is built before the advance ends. Every wait is an event: the proxy answers
    /// once it swallowed the long poll, the recorder once the engine built its third request, and the store read once
    /// a commit placed the message.
    @Test
    func blackHoledLongPollIsRepeatedFromItsPositionWithTheNextAttemptsDeadline() async throws {
        try await EngineFixture.with(proxyClock: .virtual) { fixture in
            // Arrange
            let room = try await fixture.createRoom(name: "Deadline")
            let owner = try await fixture.acquire()
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.streaming(snapshot) }
            try await fixture.net.proxy.addRule(
                ProxyMatch(path: "^/_matrix/client/v3/sync$", since: .present, query: ["timeout": "30000"]), .blackHole, times: 1)
            let recorder = SyncRecordingSender(fixture.net.coordinator)
            let stop = SyncStopSwitch()
            let task = owner.startTracked(owner.parts(sender: recorder), stop: stop)
            try await fixture.net.proxy.awaitPending(.blackHoles, .exactly(1))

            // Act
            await fixture.net.advance(by: .seconds(46), step: .seconds(1))
            try await recorder.untilSyncs(atLeast: 3, failingAtIdle: fixture.net.clocks.activity)
            let event = try await fixture.send("after the timeout", to: room)
            _ = try await owner.untilCommitted("the message is placed") { snapshot throws(StoreFailure) -> Bool? in
                try EngineProbes.placed(event, in: room, snapshot) ? true : nil
            }
            stop.request(.terminating)
            _ = try await task.value.get()

            // Assert
            let profiles = recorder.syncs.prefix(3).map(\.profile)
            #expect(profiles == [.computed(attempt: 0), .longPoll(serverTimeout: .seconds(30), attempt: 0), .longPoll(serverTimeout: .seconds(30), attempt: 1)])
            #expect(recorder.syncs[1].since == recorder.syncs[2].since)
            #expect(TimeoutProfile.longPoll(serverTimeout: .seconds(30), attempt: 1).firstByteDeadline == .seconds(150))
            await owner.release()
        }
    }

    /// A long poll black-holed on a dead connection is cancelled by the network epoch an interface change opens
    /// (after its 2 s debounce), and the engine's reissue reaches the server at once: with the clock still at the epoch,
    /// the engine builds the reissue from the same position as a request that asks the server not to wait (DC 6.3 step
    /// 3), without waiting for any timer of its own (the wait for it fails as soon as the engine's clocks go idle
    /// without it), and the server answers it (the proxy's log holds it finished, read once the engine built the request
    /// that follows the answer).
    @Test
    func blackHoledLongPollThenInterfaceChangeReissuesWithinTwoSeconds() async throws {
        try await EngineFixture.with(proxyClock: .virtual) { fixture in
            // Arrange
            _ = try await fixture.createRoom(name: "Interface")
            let owner = try await fixture.acquire()
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.streaming(snapshot) }
            await fixture.net.observe(.pathSatisfied(PrimaryInterface(name: "en0")))
            try await fixture.net.proxy.addRule(
                ProxyMatch(path: "^/_matrix/client/v3/sync$", since: .present, query: ["timeout": "30000"]), .blackHole, times: 1)
            let recorder = SyncRecordingSender(fixture.net.coordinator)
            let stop = SyncStopSwitch()
            let task = owner.startTracked(owner.parts(sender: recorder), stop: stop)
            try await fixture.net.proxy.awaitPending(.blackHoles, .exactly(1))
            let mark = try await fixture.net.proxy.logMark()
            let swallowed = recorder.syncs

            // Act
            await fixture.net.observe(.pathSatisfied(PrimaryInterface(name: "en7")))
            await fixture.net.advance(by: .seconds(2), step: .milliseconds(100))
            let epochAt = fixture.net.clocks.continuous.now
            try await recorder.untilSyncs(atLeast: 3, failingAtIdle: fixture.net.clocks.activity)
            let reissuedAt = fixture.net.clocks.continuous.now
            let built = recorder.syncs
            try await recorder.untilSyncs(atLeast: 4, failingAtIdle: fixture.net.clocks.activity)
            let reissues = try await fixture.net.proxy.finishedLog(since: mark) { $0.path == "/_matrix/client/v3/sync" && $0.query["timeout"] == "0" }
            stop.request(.terminating)
            _ = try await task.value.get()

            // Assert
            #expect(swallowed.count == 2)
            #expect(reissuedAt == epochAt)
            #expect(built.count == 3)
            #expect(built.last == RecordedSync(since: swallowed.last?.since, serverTimeout: .zero, profile: .computed(attempt: 0)))
            #expect(reissues.map(\.query["since"]) == [swallowed.last?.since?.rawValue])
            #expect(reissues.map(\.status) == [200])
            #expect(await fixture.net.coordinator.currentEpoch.value == 1)
            await owner.release()
        }
    }

    /// Three consecutive `M_UNKNOWN_POS` rejections of the stored position make a continuity loss: the engine backs
    /// off 2 s after the first and 4 s after the second (each delay read from the fixture's clock once the engine
    /// reported the backoff and parked, and advanced exactly), and after the third the stream starts again with a
    /// skeleton in the next epoch, nothing stored deleted (DC 6.8).
    @Test
    func threeRejectedPositionsBackOffTwoThenFourSecondsThenRestartTheStreamKeepingData() async throws {
        try await EngineFixture.with(proxyClock: .virtual) { fixture in
            // Arrange
            let room = try await fixture.createRoom(name: "Reset")
            let owner = try await fixture.acquire()
            let event = try await fixture.send("kept", to: room)
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.placed(event, in: room, snapshot) }
            let rejection = ReplacementResponse(status: 400, body: .json(["errcode": "M_UNKNOWN_POS", "error": "Unknown position"]))
            try await fixture.net.proxy.addRule(ProxyMatch(path: "^/_matrix/client/v3/sync$", since: .present), .replace(rejection, forward: .never), times: 3)
            let observer = RecordingSyncObserver()
            let stop = SyncStopSwitch()
            let task = owner.startTracked(owner.parts(observer: observer), stop: stop)

            // Act
            var delays: [Duration] = []
            for rejected in 1...2 {
                await observer.untilBackoffs(atLeast: rejected)
                await fixture.net.clocks.settle()
                let delay = fixture.net.clocks.nextDeadline?.after ?? .zero
                delays.append(delay)
                await fixture.net.clocks.advance(by: delay)
            }
            _ = try await owner.untilCommitted("the stream restarts in the next epoch") { snapshot throws(StoreFailure) -> Bool? in
                let epoch = try EngineProbes.epoch(snapshot)
                let streaming = try EngineProbes.streaming(snapshot)
                return epoch == 2 && streaming ? true : nil
            }
            stop.request(.terminating)
            _ = try await task.value.get()
            let kept = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.placed(event, in: room, snapshot) }
            let plan = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.planStates(snapshot) }
            let skeletons = try await fixture.initialRequests()

            // Assert
            #expect(delays == [.seconds(2), .seconds(4)])
            #expect(observer.backoffCauses == [.failure(.permanent), .failure(.permanent)])
            #expect(kept)
            #expect(skeletons == 2)
            #expect(plan.allSatisfy { $0 == 1 })
            #expect(!plan.isEmpty)
            await owner.release()
        }
    }

    /// The first request after acquisition asks the server not to wait; tuwunel taking 90 s before its first byte does
    /// not make the engine or the coordinator cancel or reissue it: one request, applied (single-process variant of
    /// BB-A24: one runtime, no agent role, no watchdog, no ledger or poster; the full test runs in W10.3).
    ///
    /// The proxy holds the computed answer before its first byte (a named hold, which only this request matches) while
    /// the coordinator's and the engine's clocks move 90 s, then lets it go. A count of the listener's sleepers would
    /// not single the request out: the long poll the first engine had open when it stopped stays at the listener,
    /// asleep on its clock, until news ends it. The engine runs as tracked work of the fixture's clocks, so the wait
    /// for the answer's commit fails at once if the engine goes idle without it.
    @Test
    func computedFirstByteAfterNinetySecondsIsNotCutBySyncEngine() async throws {
        try await EngineFixture.with(proxyClock: .virtual) { fixture in
            // Arrange
            let room = try await fixture.createRoom(name: "Computed")
            let owner = try await fixture.acquire()
            try await owner.syncUntilCommitted { snapshot throws(StoreFailure) in try EngineProbes.streaming(snapshot) }
            let before = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.token(snapshot) }
            let event = try await fixture.send("computed", to: room)
            try await fixture.net.proxy.addRule(
                ProxyMatch(path: "^/_matrix/client/v3/sync$", since: .present, query: ["timeout": "0"]),
                .hold(name: "computed", until: .release), times: 1)
            let recorder = SyncRecordingSender(fixture.net.coordinator)
            let observer = RecordingSyncObserver()
            let stop = SyncStopSwitch()
            let task = owner.startTracked(owner.parts(sender: recorder, observer: observer), stop: stop)
            try await fixture.net.proxy.awaitPending(.holdsNamed("computed"), .exactly(1))

            // Act
            await fixture.net.advance(by: .seconds(90), step: .seconds(1))
            let released = try await fixture.net.proxy.release(name: "computed")
            _ = try await owner.untilCommitted("the computed answer's position is committed") { snapshot throws(StoreFailure) in
                try EngineProbes.token(snapshot).flatMap { $0 == before ? nil : $0 }
            }
            let placed = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.placed(event, in: room, snapshot) }
            stop.request(.terminating)
            _ = try await task.value.get()

            // Assert
            #expect(released == 1)
            #expect(placed)
            #expect(recorder.syncs.first?.profile == .computed(attempt: 0))
            #expect(recorder.syncs.filter { $0.profile == .computed(attempt: 1) }.isEmpty)
            #expect(observer.activities.filter { if case .backingOff = $0 { true } else { false } }.isEmpty)
            #expect(observer.committedUnits.first == 0)
            await owner.release()
        }
    }

    /// The skeleton of a new store whose first byte takes 90 s completes as one request: the store becomes
    /// `initialized` and the proxy saw one request without `since` (attack R1-P1). The proxy holds the first byte on
    /// its virtual clock, and the test moves it and the coordinator's clocks 90 s in 5 s steps.
    @Test
    func slowFirstByteSkeletonCompletes() async throws {
        try await EngineFixture.with(proxyClock: .virtual) { fixture in
            // Arrange
            _ = try await fixture.createRoom(name: "Slow skeleton")
            let owner = try await fixture.acquire()
            try await fixture.net.proxy.addRule(ProxyMatch(path: "^/_matrix/client/v3/sync$", since: .absent), .delay(.seconds(90), at: .firstByte), times: 1)
            let stop = SyncStopSwitch()
            let task = owner.startTracked(owner.parts(), stop: stop)
            try await fixture.net.proxy.awaitPending(.waiting, .exactly(1))

            // Act
            for _ in 0..<18 {
                try await fixture.net.proxy.advanceClock(by: .seconds(5))
                await fixture.net.advance(by: .seconds(5), step: .seconds(1))
            }
            _ = try await owner.untilCommitted("the store is initialized") { snapshot throws(StoreFailure) -> Bool? in
                try EngineProbes.streaming(snapshot) ? true : nil
            }
            stop.request(.terminating)
            _ = try await task.value.get()
            let skeletons = try await fixture.initialRequests()

            // Assert
            #expect(skeletons == 1)
            await owner.release()
        }
    }
}

import FabricAPI
import FabricCore
import FabricJSON
import FabricNet
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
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
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(3)))
    func longPollFirstByteTimeoutEscalatesDeadline() async throws {
        try await EngineFixture.with(suite: "w61-firstbyte") { fixture in
            // Arrange
            let room = try await fixture.createRoom(name: "Deadline")
            let owner = try await fixture.acquire()
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.streaming(snapshot) }
            try await fixture.net.proxy.addRule(
                ProxyMatch(path: "^/_matrix/client/v3/sync$", since: .present, query: ["timeout": "30000"]), .blackHole, times: 1)
            let recorder = SyncRecordingSender(fixture.net.coordinator)
            let stop = SyncStopSwitch()
            let task = owner.start(owner.parts(sender: recorder), stop: stop)
            try await eventually("the proxy swallows the long poll") { try await fixture.net.proxy.pending().blackHoles == 1 }

            // Act
            try await fixture.net.advance(by: .seconds(46), step: .seconds(1))
            try await eventually("the long poll is repeated") { recorder.syncs.count == 3 }
            let event = try await fixture.send("after the timeout", to: room)
            try await eventually("the message arrives") { try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.placed(event, in: room, snapshot) } }
            stop.request(.terminating)
            _ = try await task.value

            // Assert
            let profiles = recorder.syncs.prefix(3).map(\.profile)
            #expect(profiles == [.computed(attempt: 0), .longPoll(serverTimeout: .seconds(30), attempt: 0), .longPoll(serverTimeout: .seconds(30), attempt: 1)])
            #expect(recorder.syncs[1].since == recorder.syncs[2].since)
            #expect(TimeoutProfile.longPoll(serverTimeout: .seconds(30), attempt: 1).firstByteDeadline == .seconds(150))
            await owner.release()
        }
    }

    /// A long poll black-holed on a dead connection is cancelled by the network epoch an interface change opens
    /// (after its 2 s debounce), and the engine's reissue reaches the server within two seconds of the epoch.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(3)))
    func blackHoledLongPollThenInterfaceChangeReissuesWithinTwoSeconds() async throws {
        try await EngineFixture.with(suite: "w61-interface") { fixture in
            // Arrange
            _ = try await fixture.createRoom(name: "Interface")
            let owner = try await fixture.acquire()
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.streaming(snapshot) }
            try await fixture.net.observe(.pathSatisfied(PrimaryInterface(name: "en0")))
            try await fixture.net.proxy.addRule(
                ProxyMatch(path: "^/_matrix/client/v3/sync$", since: .present, query: ["timeout": "30000"]), .blackHole, times: 1)
            let stop = SyncStopSwitch()
            let task = owner.start(owner.parts(), stop: stop)
            try await eventually("the proxy swallows the long poll") { try await fixture.net.proxy.pending().blackHoles == 1 }
            let before = try await fixture.continuations()

            // Act
            try await fixture.net.observe(.pathSatisfied(PrimaryInterface(name: "en7")))
            try await fixture.net.advance(by: .seconds(2), step: .milliseconds(100))
            let epochAt = ContinuousClock.now
            try await eventually("the engine reissues", timeout: .seconds(5)) { try await fixture.continuations() > before }
            let elapsed = ContinuousClock.now - epochAt
            stop.request(.terminating)
            _ = try await task.value

            // Assert
            #expect(elapsed < .seconds(2))
            #expect(await fixture.net.coordinator.currentEpoch.value == 1)
            await owner.release()
        }
    }

    /// The first request after acquisition asks the server not to wait; tuwunel taking 90 s before its first byte does
    /// not make the engine or the coordinator cancel or reissue it: one request, applied (single-process variant of
    /// BB-A24: one runtime, no agent role, no watchdog, no ledger or poster; the full test runs in W10.3).
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(3)))
    func computedFirstByteAfterNinetySecondsIsNotCutBySyncEngine() async throws {
        try await EngineFixture.with(suite: "w61-computed", proxyClock: .virtual) { fixture in
            // Arrange
            let room = try await fixture.createRoom(name: "Computed")
            let owner = try await fixture.acquire()
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.streaming(snapshot) }
            let event = try await fixture.send("computed", to: room)
            try await fixture.net.proxy.addRule(
                ProxyMatch(path: "^/_matrix/client/v3/sync$", since: .present, query: ["timeout": "0"]), .delay(.seconds(90), at: .firstByte), times: 1)
            let recorder = SyncRecordingSender(fixture.net.coordinator)
            let observer = RecordingSyncObserver()
            let stop = SyncStopSwitch()
            let task = owner.start(owner.parts(sender: recorder, observer: observer), stop: stop)
            try await eventually("the proxy withholds the first byte") { try await fixture.net.proxy.pending().waitingMilliseconds.count == 1 }

            // Act
            for _ in 0..<18 {
                try await fixture.net.proxy.advanceClock(by: .seconds(5))
                try await fixture.net.advance(by: .seconds(5), step: .seconds(1))
            }
            try await eventually("the computed response is applied") {
                try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.placed(event, in: room, snapshot) }
            }
            stop.request(.terminating)
            _ = try await task.value

            // Assert
            #expect(recorder.syncs.first?.profile == .computed(attempt: 0))
            #expect(recorder.syncs.filter { $0.profile == .computed(attempt: 1) }.isEmpty)
            #expect(observer.activities.filter { if case .backingOff = $0 { true } else { false } }.isEmpty)
            #expect(observer.committedUnits.first == 0)
            await owner.release()
        }
    }

    /// The skeleton of a new store whose first byte takes 90 s completes as one request: the store becomes
    /// `initialized` and the proxy saw one request without `since` (attack R1-P1).
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(3)))
    func slowFirstByteSkeletonCompletes() async throws {
        try await EngineFixture.with(suite: "w61-skeleton", proxyClock: .virtual) { fixture in
            // Arrange
            _ = try await fixture.createRoom(name: "Slow skeleton")
            let owner = try await fixture.acquire()
            try await fixture.net.proxy.addRule(ProxyMatch(path: "^/_matrix/client/v3/sync$", since: .absent), .delay(.seconds(90), at: .firstByte), times: 1)
            let stop = SyncStopSwitch()
            let task = owner.start(owner.parts(), stop: stop)
            try await eventually("the proxy withholds the skeleton's first byte") { try await fixture.net.proxy.pending().waitingMilliseconds.count == 1 }

            // Act
            for _ in 0..<18 {
                try await fixture.net.proxy.advanceClock(by: .seconds(5))
                try await fixture.net.advance(by: .seconds(5), step: .seconds(1))
            }
            try await eventually("the store is initialized") { try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.streaming(snapshot) } }
            stop.request(.terminating)
            _ = try await task.value
            let skeletons = try await fixture.initialRequests()

            // Assert
            #expect(skeletons == 1)
            await owner.release()
        }
    }

    /// Three consecutive `M_UNKNOWN_POS` rejections of the stored position make a continuity loss: the stream starts
    /// again with a skeleton in the next epoch, and nothing stored is deleted (DC 6.8).
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(3)))
    func positionRejectedTriggersStreamResetKeepingData() async throws {
        try await EngineFixture.with(suite: "w61-unknownpos") { fixture in
            // Arrange
            let room = try await fixture.createRoom(name: "Reset")
            let owner = try await fixture.acquire()
            let event = try await fixture.send("kept", to: room)
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.placed(event, in: room, snapshot) }
            let rejection = ReplacementResponse(status: 400, body: .json(["errcode": "M_UNKNOWN_POS", "error": "Unknown position"]))
            try await fixture.net.proxy.addRule(ProxyMatch(path: "^/_matrix/client/v3/sync$", since: .present), .replace(rejection, forward: .never), times: 3)

            // Act
            try await owner.syncOnce(time: .system) { snapshot throws(StoreFailure) in
                let epoch = try EngineProbes.epoch(snapshot)
                let streaming = try EngineProbes.streaming(snapshot)
                return epoch == 2 && streaming
            }
            let kept = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.placed(event, in: room, snapshot) }
            let plan = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.planStates(snapshot) }
            let skeletons = try await fixture.initialRequests()

            // Assert
            #expect(kept)
            #expect(skeletons == 2)
            #expect(plan.allSatisfy { $0 == 1 })
            #expect(!plan.isEmpty)
            await owner.release()
        }
    }
}

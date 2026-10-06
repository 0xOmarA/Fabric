import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Yields as the sync engine meets them (DC 6.3 step 5; backbone 3.3; attacks R3-PERFORMANCE-01, R3-PERFORMANCE-04).
/// Single-process variants: the engine's stop is set directly, as the owner's runtime sets it at a yield; the
/// two-process BB-A33 runs in W10.3. The oracle is the proxy's request counters and the store.
@Suite(.scratchDirectory)
struct SyncEngineYieldTests {
    /// A yield while the request has received no byte (black-holed by the proxy) cancels it at once: the engine
    /// returns within a second, the stored position is unchanged and no further request is issued.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func yieldBeforeFirstByteCancelsAtOnce() async throws {
        try await EngineFixture.with(suite: "w61-yield-idle") { fixture in
            // Arrange
            _ = try await fixture.createRoom(name: "Yield")
            let owner = try await fixture.acquire()
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.streaming(snapshot) }
            let position = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.token(snapshot) }
            let before = try await fixture.continuations()
            try await fixture.net.proxy.addRule(ProxyMatch(path: "^/_matrix/client/v3/sync$", since: .present), .blackHole, times: 1)
            let stop = SyncStopSwitch()
            let task = owner.start(owner.parts(), stop: stop)
            try await eventually("the proxy swallows the request") { try await fixture.net.proxy.pending().blackHoles == 1 }

            // Act
            let yieldedAt = ContinuousClock.now
            stop.request(.requested)
            let reason = try await task.value
            let elapsed = ContinuousClock.now - yieldedAt
            let after = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.token(snapshot) }
            let requests = try await fixture.continuations()

            // Assert
            #expect(reason == .requested)
            #expect(elapsed < .seconds(1))
            #expect(after == position)
            #expect(requests - before == 1)
            await owner.release()
        }
    }

    /// A yield while the response is arriving (throttled by the proxy to 20 KB/s) lets it finish: every unit commits,
    /// the position advances to its `next_batch`, and the engine returns without requesting again.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func yieldMidResponseFinishesFinalSegmentWithoutReRequest() async throws {
        try await EngineFixture.with(suite: "w61-yield-flowing") { fixture in
            // Arrange
            let room = try await fixture.createRoom(name: "Flowing")
            let owner = try await fixture.acquire()
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.streaming(snapshot) }
            var sent: [EventId] = []
            for index in 0..<15 {
                sent.append(try await fixture.send(String(repeating: "x", count: 8_000) + " \(index)", to: room))
            }
            let last = try #require(sent.last)
            let before = try await fixture.continuations()
            try await fixture.net.proxy.addRule(
                ProxyMatch(path: "^/_matrix/client/v3/sync$", since: .present, query: ["timeout": "0"]), .throttle(bytesPerSecond: 20_000), times: 1)
            let observer = RecordingSyncObserver()
            let stop = SyncStopSwitch()
            let task = owner.start(owner.parts(observer: observer), stop: stop)
            try await eventually("response bytes flow", timeout: .seconds(20)) { !observer.byteReports.isEmpty }

            // Act
            stop.request(.requested)
            let reason = try await task.value
            let placed = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.placed(last, in: room, snapshot) }
            let after = try await fixture.continuations()

            // Assert
            #expect(reason == .requested)
            #expect(placed)
            #expect(after - before == 1)
            #expect(observer.committedUnits.last != nil)
            await owner.release()
        }
    }
}

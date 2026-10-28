import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// Interruptions of the bootstrap job are re-runs, never failures (DC 6.5 "Resumable and bounded"; C82): a kill or
/// a cancellation while a chunk is in flight returns its rooms to pending without spending the attempts that leave a
/// room which cannot be applied to the stream and repair. The proxy black-holes each chunk request, so every
/// interruption lands while the request is at the server, whatever the machine's load.
@Suite(.scratchDirectory)
struct SyncEngineBootstrapResumeTests {
    /// Four jobs in a row are cancelled while their chunk request is at the server (more than
    /// `BootstrapPlanStore.attemptLimit`), then a fifth runs unhindered: every room is still pending for it, so it
    /// applies all of them, every plan row is done and every room reaches full state coverage. A job that finds no
    /// pending room (its rooms spent their attempts) returns at once, and the final job then applies nothing.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(4)))
    func chunkCancelledAtTheServerMoreTimesThanTheAttemptLimitStillCompletes() async throws {
        try await EngineFixture.with(suite: "w61-bootstrap-resume") { fixture in
            // Arrange
            var rooms: [RoomId] = []
            for index in 0..<4 {
                let room = try await fixture.createRoom(name: "Resume \(index)")
                try await fixture.sendState("m.room.topic", content: ["topic": .string("topic \(index)")], to: room)
                rooms.append(room)
            }
            let owner = try await fixture.acquire()
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.streaming(snapshot) }
            let interruptions = Int(BootstrapPlanStore.attemptLimit) + 1
            try await fixture.net.proxy.addRule(ProxyMatch(path: "^/_matrix/client/v3/sync$", since: .absent), .blackHole, times: interruptions)
            for interruption in 1...interruptions {
                let job = BootstrapJob(parts: owner.parts(), stop: SyncStopSwitch())
                let finished = JobCompletion()
                let task = Task {
                    let report = try await job.drain()
                    finished.markFinished()
                    return report
                }
                try await eventually("chunk request \(interruption) is swallowed or the job finds nothing pending") {
                    try await fixture.net.proxy.pending().blackHoles == interruption || finished.isFinished
                }
                task.cancel()
                _ = await task.result
            }

            // Act
            let report = try await BootstrapJob(parts: owner.parts(), stop: SyncStopSwitch()).drain()
            let plan = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.planStates(snapshot) }
            let resumed = rooms
            let coverages = try await owner.read { snapshot throws(StoreFailure) in
                var coverages: [String?] = []
                for room in resumed {
                    coverages.append(try EngineProbes.coverage(of: room, snapshot))
                }
                return coverages
            }

            // Assert
            #expect(report.rooms == plan.count)
            #expect(report.failedChunks == 0)
            #expect(plan.count >= rooms.count)
            #expect(plan.allSatisfy { $0 == 3 })
            #expect(coverages.allSatisfy { $0?.hasSuffix("|2") == true })
            await owner.release()
        }
    }

    /// A 503 says the server is unavailable, not that the chunk is wrong, so it spends no attempt: the proxy answers
    /// one more chunk request than `BootstrapPlanStore.attemptLimit` with 503, each failure followed by a backoff on
    /// the job's own test clock, and the next request, forwarded to tuwunel, still finds every room pending and
    /// applies all of them.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(4)))
    func unavailableServerSpendsNoAttemptAndTheChunkCompletesAfterward() async throws {
        try await EngineFixture.with(suite: "w61-bootstrap-unavailable") { fixture in
            // Arrange
            for index in 0..<2 {
                _ = try await fixture.createRoom(name: "Unavailable \(index)")
            }
            let owner = try await fixture.acquire()
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.streaming(snapshot) }
            let outages = Int(BootstrapPlanStore.attemptLimit) + 1
            try await fixture.net.proxy.addRule(
                ProxyMatch(path: "^/_matrix/client/v3/sync$", since: .absent),
                .replace(ReplacementResponse(status: 503, body: .text("<html>Service Unavailable</html>"), contentType: "text/html"), forward: .never),
                times: outages)
            let requestsBefore = try await fixture.initialRequests()
            let jobClocks = TestTimeSource()
            let job = BootstrapJob(parts: owner.parts(time: jobClocks.timeSource), stop: SyncStopSwitch())

            // Act
            let task = Task { try await job.drain() }
            for outage in 1...outages {
                try await eventually("chunk request \(outage) answers 503 and the job backs off") {
                    try await fixture.initialRequests() - requestsBefore == outage && jobClocks.continuous.sleeperCount == 1
                }
                await jobClocks.advance(by: .seconds(3_600))
            }
            let report = try await task.value
            let requests = try await fixture.initialRequests() - requestsBefore
            let plan = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.planStates(snapshot) }

            // Assert
            #expect(report.failedChunks == outages)
            #expect(report.rooms == plan.count)
            #expect(requests == outages + 1)
            #expect(plan.count >= 2)
            #expect(plan.allSatisfy { $0 == 3 })
            await owner.release()
        }
    }
}

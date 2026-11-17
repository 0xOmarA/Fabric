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
    /// applies all of them, every plan row is done and every room reaches full state coverage. Each job is cancelled
    /// once the proxy swallowed its chunk request; a job started when no room is pending (its rooms spent their
    /// attempts) sends none and returns at once, and the final job then applies nothing.
    @Test
    func chunkCancelledAtTheServerMoreTimesThanTheAttemptLimitStillCompletes() async throws {
        try await EngineFixture.with(proxyClock: .virtual) { fixture in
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
            var swallowed = 0
            for _ in 1...interruptions {
                let pending = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.planStates(snapshot) }.contains(1)
                let job = BootstrapJob(parts: owner.parts(), stop: SyncStopSwitch())
                let task = Task { try await job.drain() }
                if pending {
                    swallowed += 1
                    try await fixture.net.proxy.awaitPending(.blackHoles, .exactly(swallowed))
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
    /// the job's own test clock (awaited as the clock's sleeper, then advanced past), and the next request, forwarded
    /// to tuwunel, still finds every room pending and applies all of them.
    @Test
    func unavailableServerSpendsNoAttemptAndTheChunkCompletesAfterward() async throws {
        try await EngineFixture.with(proxyClock: .virtual) { fixture in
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
            let finished = WakeSignal()
            let task = Task {
                defer { finished.notify() }
                return try await job.drain()
            }
            var requestsAtBackoff: [Int] = []
            for _ in 1...outages {
                guard case .slept = await JobNext.of(finished: finished, clocks: jobClocks) else {
                    break
                }
                requestsAtBackoff.append(try await fixture.initialRequests() - requestsBefore)
                await jobClocks.advance(by: .seconds(3_600))
            }
            let afterTheOutages = await JobNext.of(finished: finished, clocks: jobClocks)
            if afterTheOutages == .slept {
                task.cancel()
            }
            let report = try await task.value
            let requests = try await fixture.initialRequests() - requestsBefore
            let plan = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.planStates(snapshot) }

            // Assert
            #expect(requestsAtBackoff == Array(1...outages))
            #expect(afterTheOutages == .ended)
            #expect(report.failedChunks == outages)
            #expect(report.rooms == plan.count)
            #expect(requests == outages + 1)
            #expect(plan.count >= 2)
            #expect(plan.allSatisfy { $0 == 3 })
            await owner.release()
        }
    }

    /// A chunk the server answers with a failure (a body that never parses, a definitive 400, a 500 for a snapshot it
    /// cannot build) spends its rooms' attempts: the job requests it `BootstrapPlanStore.attemptLimit` times, each
    /// failure followed by a backoff on the job's own test clock (awaited as the clock's sleeper, then advanced past),
    /// then finds nothing pending and returns, leaving the rooms pending for the stream and repair instead of retrying
    /// them for ever. After the last backoff the job's return is raced against another sleeper on its clock: a job that
    /// requested once more would back off again before returning, and the test then stops it and fails at once.
    @Test(arguments: ChunkAnswer.allCases)
    func chunkAnsweredWithAFailureSpendsAnAttemptEachTimeAndStopsAtTheLimit(answer: ChunkAnswer) async throws {
        try await EngineFixture.with(proxyClock: .virtual) { fixture in
            // Arrange
            for index in 0..<2 {
                _ = try await fixture.createRoom(name: "Failing \(index)")
            }
            let owner = try await fixture.acquire()
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.streaming(snapshot) }
            let planned = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.planStates(snapshot) }
            try await fixture.net.proxy.addRule(ProxyMatch(path: "^/_matrix/client/v3/sync$", since: .absent), .replace(answer.response, forward: .never))
            let requestsBefore = try await fixture.initialRequests()
            let limit = Int(BootstrapPlanStore.attemptLimit)
            let jobClocks = TestTimeSource()
            let job = BootstrapJob(parts: owner.parts(time: jobClocks.timeSource), stop: SyncStopSwitch())

            // Act
            let finished = WakeSignal()
            let task = Task {
                defer { finished.notify() }
                return try await job.drain()
            }
            var requestsAtBackoff: [Int] = []
            for _ in 1...limit {
                guard case .slept = await JobNext.of(finished: finished, clocks: jobClocks) else {
                    break
                }
                requestsAtBackoff.append(try await fixture.initialRequests() - requestsBefore)
                await jobClocks.advance(by: .seconds(3_600))
            }
            let afterLimit = await JobAfterLastBackoff.of(task, clocks: jobClocks)
            let report = try await task.value
            let requests = try await fixture.initialRequests() - requestsBefore
            let plan = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.planStates(snapshot) }

            // Assert
            #expect(afterLimit == .returned)
            #expect(requestsAtBackoff == Array(1...limit))
            #expect(report.failedChunks == limit)
            #expect(report.rooms == 0)
            #expect(requests == limit)
            #expect(plan == planned)
            #expect(plan.allSatisfy { $0 == 1 })
            await owner.release()
        }
    }

}

/// How the proxy answers every chunk request in `chunkAnsweredWithAFailureSpendsAnAttemptEachTimeAndStopsAtTheLimit`.
enum ChunkAnswer: String, CaseIterable, Sendable {
    /// A 200 whose JSON is cut off.
    case unreadable
    /// A definitive 400 `M_INVALID_PARAM`.
    case rejected
    /// A 500 `M_UNKNOWN`, as for one room's snapshot the server cannot build.
    case internalError

    /// The replacement response.
    var response: ReplacementResponse {
        switch self {
        case .unreadable:
            ReplacementResponse(status: 200, body: .text("{\"rooms\": {\"join\": "))
        case .rejected:
            ReplacementResponse(status: 400, body: .json(["errcode": "M_INVALID_PARAM", "error": "bad filter"]))
        case .internalError:
            ReplacementResponse(status: 500, body: .json(["errcode": "M_UNKNOWN", "error": "snapshot failed"]))
        }
    }
}

/// What a bootstrap job did once the test moved its clock past the backoff of its last allowed attempt.
enum JobAfterLastBackoff: Sendable, Equatable {
    /// It returned (or threw) without sleeping again.
    case returned
    /// It slept on its clock again, the backoff of one attempt more; the test cancelled it.
    case backedOffAgain

    /// Races `task`'s end against a new sleeper on `clocks`, which only a further failed attempt makes. Each side
    /// excludes the other, so the outcome is decided by the job alone; a job that backs off again is cancelled so the
    /// race ends.
    static func of(_ task: Task<BootstrapReport, any Error>, clocks: TestTimeSource) async -> JobAfterLastBackoff {
        await withTaskGroup(of: JobAfterLastBackoff?.self, returning: JobAfterLastBackoff.self) { group in
            group.addTask {
                _ = await task.result
                return .returned
            }
            group.addTask {
                await clocks.continuous.sleepers(atLeast: 1) == .reached ? .backedOffAgain : nil
            }
            var first: JobAfterLastBackoff = .returned
            for await outcome in group {
                if let outcome {
                    first = outcome
                    break
                }
            }
            if first == .backedOffAgain {
                task.cancel()
            }
            group.cancelAll()
            return first
        }
    }
}

/// What a job on a test clock did next: slept on the clock (a backoff) or ended. A wait for the job's next backoff races
/// its end, so a job that stops backing off sooner than the test expects ends the wait instead of leaving it parked.
enum JobNext: Sendable, Equatable {
    /// It slept on its clock.
    case slept
    /// It returned or threw.
    case ended

    /// Races `finished`, notified when the job's task ends, against a sleeper on `clocks`.
    static func of(finished: WakeSignal, clocks: TestTimeSource) async -> JobNext {
        await withTaskGroup(of: JobNext?.self, returning: JobNext.self) { group in
            group.addTask {
                await finished.wait(since: 0)
                return Task.isCancelled ? nil : .ended
            }
            group.addTask {
                await clocks.continuous.sleepers(atLeast: 1) == .reached ? .slept : nil
            }
            var first = JobNext.ended
            for await outcome in group {
                if let outcome {
                    first = outcome
                    break
                }
            }
            group.cancelAll()
            return first
        }
    }
}

import FabricAPI
import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// The engine's loop over a scripted server (DC 6.3 steps 2, 4 and 6 and the failure table; 6.2, 6.8; backbone 2.3).
/// The script stands in for the server so each failure sequence is exact; backoff runs on a manual clock whose
/// sleepers a `SleeperWaker` wakes at their deadlines, so the delays are counted, not waited. Weaker oracle: the expected decisions are the design's tables.
@Suite(.scratchDirectory)
struct SyncEngineLoopTests {
    /// From the third consecutive long poll that returns at once with no data and the same `next_batch`, the engine
    /// backs off (1 s, doubling); the skeleton asks the server not to wait and every request after it is a long poll.
    @Test func immediateEmptyLongPollsBackOffFromTheThird() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1")))
        local.server.answer(since: "s1", with: .body(SyntheticSync.response(nextBatch: "s1")))
        let observer = LoopObserver()
        let time = ManualTimeSource()
        let waker = SleeperWaker.start(time)

        // Act
        let outcome = try await local.run(observer: observer, time: time.timeSource) {
            observer.recordedActivities.contains(.backingOff(.nonAdvancing(consecutive: 4)))
        }
        waker.cancel()

        // Assert
        let backoffs = observer.recordedActivities.compactMap { activity -> Int? in
            guard case .backingOff(.nonAdvancing(let consecutive)) = activity else {
                return nil
            }
            return consecutive
        }
        #expect(backoffs.prefix(2) == [3, 4])
        #expect(local.server.requests.prefix(3).map(\.serverTimeout) == [.zero, .seconds(30), .seconds(30)])
        #expect((try? outcome.get()) == .terminating)
    }

    /// Five unreadable responses in a row report `unreadableResponses` while the engine keeps retrying (backbone 2.7).
    @Test func fiveUnreadableResponsesReportHealthAndKeepRetrying() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        local.server.answer(since: nil, with: .body(Array("{\"next_batch\": \"s1\", \"rooms\": {".utf8)))
        let observer = LoopObserver()
        let time = ManualTimeSource()
        let waker = SleeperWaker.start(time)

        // Act
        let outcome = try await local.run(observer: observer, time: time.timeSource) {
            local.server.requests.count >= 7
        }
        waker.cancel()

        // Assert
        let unreadable = observer.recordedActivities.compactMap { activity -> Int? in
            guard case .backingOff(.unreadable(let consecutive)) = activity else {
                return nil
            }
            return consecutive
        }
        #expect(unreadable.prefix(6) == [1, 2, 3, 4, 5, 6])
        #expect(observer.recordedHealth.first == .unreadableResponses)
        #expect((try? outcome.get()) == .terminating)
    }

    /// A stored position written under another live filter (its delivery digest differs) is a continuity loss: the
    /// next request is a skeleton in the next epoch, and the stored data stays (DC 6.2, 6.8).
    @Test func changedLiveFilterDigestStartsANewStream() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        try await local.storePosition(token: "old", epoch: 4, digest: Array(repeating: 7, count: 32))
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "fresh")))
        local.server.answer(since: "fresh", with: .body(SyntheticSync.response(nextBatch: "fresh")))

        // Act
        try await local.sync { snapshot throws(StoreFailure) in
            guard case .stored(let record) = try snapshot.streamPosition(), case .streaming(let token) = record.phase else {
                return false
            }
            return token.rawValue == "fresh"
        }
        let epoch = try await local.read { snapshot throws(StoreFailure) -> Int64? in
            guard case .stored(let record) = try snapshot.streamPosition() else {
                return nil
            }
            return record.continuityEpoch
        }

        // Assert
        #expect(local.server.requests.first?.since == nil)
        #expect(local.server.requests.contains { $0.since?.rawValue == "old" } == false)
        #expect(epoch == 5)
    }

    /// The first response a new engine instance receives has an unobserved window even though its `since` is stored;
    /// a response whose `since` came from a response this instance received has a continuous window (backbone 2.3).
    @Test func observationWindowIsContinuousOnlyForThisInstancesOwnPositions() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        let me = LocalEngine.me.rawValue
        let room = "!w:example.org"
        let joined = SyntheticSync.room(room, state: SyntheticSync.baseState(room: room, creator: me, encrypted: false) + [SyntheticSync.ownJoin(of: room, user: me)], timeline: [])
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1", joined: [joined])))
        try await local.sync { snapshot throws(StoreFailure) in try CatchUpScript.position(snapshot) == "s1" }
        local.server.answer(since: "s1", with: .body(SyntheticSync.response(nextBatch: "s2", joined: [SyntheticSync.room(room, state: [], timeline: [SyntheticSync.message("$a", sender: me, body: "a")])])))
        local.server.answer(since: "s2", with: .body(SyntheticSync.response(nextBatch: "s3", joined: [SyntheticSync.room(room, state: [], timeline: [SyntheticSync.message("$b", sender: me, body: "b")])])))
        local.server.answer(since: "s3", with: .body(SyntheticSync.response(nextBatch: "s3")))
        let subscription = local.feed.subscribeToEveryCommit()

        // Act
        try await local.sync { snapshot throws(StoreFailure) in try CatchUpScript.position(snapshot) == "s3" }
        let windows = subscription.drain().compactMap { record -> ObservationWindow? in
            guard case .syncBatch(_, .incremental(let window), _, _) = record.origin else {
                return nil
            }
            return window
        }

        // Assert
        #expect(windows.first == .unobserved)
        guard windows.count >= 2, case .continuous = windows[1] else {
            Issue.record("the second response's window is not continuous: \(windows)")
            return
        }
    }

    /// A locked account (`M_USER_LOCKED`, which the classifier reads as `accountRestricted(.locked)` whatever its
    /// `soft_logout`) blocks the engine for the user's action and keeps polling at the maintenance profile, the spec's
    /// "rate-limited requests to /sync ... to detect when the lock has been lifted": ten refusals wait 2 s doubling to
    /// 1,024 s (2,046 s in all, where `userVisible` would cap at 60 s and `mustSucceed` at 300 s), the loop never ends
    /// with the session, and the answer after the lift commits its batch.
    @Test func lockedAccountKeepsPollingAtTheMaintenanceRateUntilTheLockLifts() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        let locked = ScriptedSyncAnswer.failure(.authentication(.accountRestricted(.locked, reason: nil)))
        local.server.enqueue(Array(repeating: locked, count: 10) + [.body(SyntheticSync.response(nextBatch: "s1"))])
        let time = ManualTimeSource()
        let observer = FirstApplyObserver(clock: time.continuous)
        let waker = SleeperWaker.start(time)

        // Act
        let stop = try await local.sync(observer: observer, time: time.timeSource) { snapshot throws(StoreFailure) in
            try CatchUpScript.position(snapshot) == "s1"
        }
        waker.cancel()

        // Assert
        let blocked = observer.recorded.recordedActivities.filter { $0 == .blocked(.credentials(.userActionRequired)) }
        #expect(blocked.count == 10)
        #expect(local.server.requests.count >= 11)
        #expect(observer.elapsedAtFirstApply == .seconds(2_046))
        #expect(stop == .terminating)
    }

    /// `M_RESOURCE_LIMIT_EXCEEDED` blocks the engine with the resource-limit health, which carries the contact and the
    /// message the server sent (DC 6.3; CR-W6-16), and retries; a session that ended ends the loop with its typed exit.
    @Test func resourceLimitBlocksAndEndedSessionExits() async throws {
        // Arrange
        let limit = ResourceLimit(adminContact: UserText("mailto:admin@example.org"), message: UserText("This server has exceeded its monthly user limit"))
        let limited = try await LocalEngine.make()
        limited.server.answer(since: nil, with: .failure(.rejected(.resourceLimitExceeded(limit), status: 403)))
        let ended = try await LocalEngine.make()
        ended.server.answer(since: nil, with: .failure(.authentication(.notSignedIn)))
        let limitedObserver = LoopObserver()
        let endedObserver = LoopObserver()
        let time = ManualTimeSource()
        let waker = SleeperWaker.start(time)

        // Act
        let limitedOutcome = try await limited.run(observer: limitedObserver, time: time.timeSource) {
            limited.server.requests.count >= 3
        }
        let endedOutcome = try await ended.run(observer: endedObserver, time: time.timeSource) {
            ended.server.requests.count >= 1
        }
        waker.cancel()

        // Assert
        #expect(limitedObserver.recordedActivities.contains(.blocked(.resourceLimit)))
        #expect(limitedObserver.recordedHealth.first == .resourceLimited(limit))
        #expect((try? limitedOutcome.get()) == .terminating)
        guard case .failure(let failure) = endedOutcome else {
            Issue.record("the loop did not end with the session")
            return
        }
        #expect(failure == .sessionEnded)
    }
}

/// Records the engine's activity, and how far the test's clock had moved when the engine first applied a response,
/// which is exactly the backoff the refusals before it waited (the clock moves only when the engine sleeps).
private final class FirstApplyObserver: SyncObserver {
    /// The activity and health record.
    let recorded = LoopObserver()
    /// The engine's continuous clock.
    private let clock: ManualClock
    /// The clock's movement at the first `applying`, once seen.
    private let firstApply = Mutex<Duration?>(nil)

    /// An observer reading `clock`.
    init(clock: ManualClock) {
        self.clock = clock
    }

    /// The clock's movement at the first `applying`, nil before it.
    var elapsedAtFirstApply: Duration? {
        firstApply.withLock { $0 }
    }

    /// Records the activity, and the clock at the first `applying`.
    func activity(_ activity: SyncActivity) {
        if case .applying = activity {
            let elapsed = clock.now.offset
            firstApply.withLock { $0 = $0 ?? elapsed }
        }
        recorded.activity(activity)
    }

    /// Ignored.
    func progressed(_ progress: SyncProgress) {}

    /// Records a health value.
    func health(_ health: SyncHealth) {
        recorded.health(health)
    }

    /// Ignored.
    func freshness(_ freshness: StreamFreshness) {}
}

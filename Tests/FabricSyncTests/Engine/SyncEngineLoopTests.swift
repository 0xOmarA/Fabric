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
/// The script stands in for the server so each failure sequence is exact, and each run ends where the script ends;
/// backoff runs on the store's manual clock, whose sleepers the run wakes at their deadlines (`sleeps: .wake`), so the
/// delays are counted, not waited. Weaker oracle: the expected decisions are the design's tables.
@Suite(.scratchDirectory)
struct SyncEngineLoopTests {
    /// From the third consecutive long poll that returns at once with no data and the same `next_batch`, the engine
    /// backs off (1 s, doubling); the skeleton asks the server not to wait and every request after it is a long poll.
    /// The script answers five requests: the skeleton and four immediate empty polls, the third and fourth of which
    /// back off 1 s and 2 s, so the sixth request parks after exactly 3 s of the manual clock.
    @Test func immediateEmptyLongPollsBackOffFromTheThird() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1")))
        local.server.answer(since: "s1", with: .body(SyntheticSync.response(nextBatch: "s1")))
        local.server.endScript(afterRequests: 5)
        let observer = LoopObserver()

        // Act
        let outcome = await local.start(observer: observer).stopWhenScriptEnds(sleeps: .wake)

        // Assert
        let backoffs = observer.recordedActivities.compactMap { activity -> Int? in
            guard case .backingOff(.nonAdvancing(let consecutive)) = activity else {
                return nil
            }
            return consecutive
        }
        #expect(backoffs == [3, 4])
        #expect(local.server.requests.map(\.serverTimeout) == [.zero] + Array(repeating: .seconds(30), count: 5))
        #expect(local.time.continuous.now.offset == .seconds(3))
        #expect(outcome == .parked(["s1"], .success(.terminating)))
    }

    /// Five unreadable responses in a row report `unreadableResponses` while the engine keeps retrying (backbone 2.7):
    /// six unreadable answers back off 2 s doubling at the maintenance profile (126 s of the manual clock), the health
    /// is reported once, with the fifth backoff (after four), and the seventh request parks.
    @Test func fiveUnreadableResponsesReportHealthAndKeepRetrying() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        local.server.answer(since: nil, with: .body(Array("{\"next_batch\": \"s1\", \"rooms\": {".utf8)))
        local.server.endScript(afterRequests: 6)
        let observer = LoopObserver()

        // Act
        let outcome = await local.start(observer: observer).stopWhenScriptEnds(sleeps: .wake)

        // Assert
        let unreadable = observer.recordedActivities.compactMap { activity -> Int? in
            guard case .backingOff(.unreadable(let consecutive)) = activity else {
                return nil
            }
            return consecutive
        }
        #expect(unreadable == [1, 2, 3, 4, 5, 6])
        #expect(observer.recordedHealth == [.unreadableResponses])
        #expect(observer.backoffsBeforeFirstHealth == 4)
        #expect(local.server.requests.count == 7)
        #expect(local.time.continuous.now.offset == .seconds(126))
        #expect(outcome == .parked([nil], .success(.terminating)))
    }

    /// A stored position written under another live filter (its delivery digest differs) is a continuity loss: the
    /// next request is a skeleton in the next epoch, and the stored data stays (DC 6.2, 6.8).
    @Test func changedLiveFilterDigestStartsANewStream() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        try await local.storePosition(token: "old", epoch: 4, digest: Array(repeating: 7, count: 32))
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "fresh")))

        // Act
        let reason = try await local.apply(through: "fresh")
        let epoch = try await local.read { snapshot throws(StoreFailure) -> Int64? in
            guard case .stored(let record) = try snapshot.streamPosition() else {
                return nil
            }
            return record.continuityEpoch
        }
        let token = try await local.read { snapshot throws(StoreFailure) in try EngineStore.position(snapshot) }

        // Assert
        #expect(local.server.requests.map(\.since?.rawValue) == [nil, "fresh"])
        #expect(epoch == 5)
        #expect(token == "fresh")
        #expect(reason == .terminating)
    }

    /// The first response a new engine instance receives has an unobserved window even though its `since` is stored;
    /// a response whose `since` came from a response this instance received has a continuous window spanning the
    /// time between the two receipts (backbone 2.3): 4 s of the manual clock between the two responses.
    @Test func observationWindowIsContinuousOnlyForThisInstancesOwnPositions() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        let me = LocalEngine.me.rawValue
        let room = "!w:example.org"
        let joined = SyntheticSync.room(room, state: SyntheticSync.baseState(room: room, creator: me, encrypted: false) + [SyntheticSync.ownJoin(of: room, user: me)], timeline: [])
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1", joined: [joined])))
        try await local.apply(through: "s1")
        local.server.answer(since: "s1", with: .body(SyntheticSync.response(nextBatch: "s2", joined: [SyntheticSync.room(room, state: [], timeline: [SyntheticSync.message("$a", sender: me, body: "a")])])))
        let subscription = local.feed.subscribeToEveryCommit()

        // Act
        let run = local.start()
        await local.server.parked(since: "s2")
        await local.time.advance(by: .seconds(4))
        local.server.answer(since: "s2", with: .body(SyntheticSync.response(nextBatch: "s3", joined: [SyntheticSync.room(room, state: [], timeline: [SyntheticSync.message("$b", sender: me, body: "b")])])))
        let reason = try await run.stop(whenParkedFrom: "s3")
        let windows = MachineReceiptScript.windows(subscription.drain())

        // Assert
        #expect(windows == [.unobserved, .continuous(span: .seconds(4))])
        #expect(local.server.requests.map(\.since?.rawValue) == [nil, "s1", "s1", "s2", "s3"])
        #expect(reason == .terminating)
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
        let observer = FirstApplyObserver(clock: local.time.continuous)

        // Act
        let stop = try await local.apply(through: "s1", observer: observer, sleeps: .wake)

        // Assert
        let blocked = observer.recorded.recordedActivities.filter { $0 == .blocked(.credentials(.userActionRequired)) }
        #expect(blocked.count == 10)
        #expect(local.server.requests.count == 12)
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
        limited.server.endScript(afterRequests: 3)
        let ended = try await LocalEngine.make()
        ended.server.answer(since: nil, with: .failure(.authentication(.notSignedIn)))
        let limitedObserver = LoopObserver()
        let endedObserver = LoopObserver()

        // Act
        let limitedOutcome = await limited.start(observer: limitedObserver).stopWhenScriptEnds(sleeps: .wake)
        let endedOutcome = await ended.start(observer: endedObserver).stopWhenScriptEnds()

        // Assert
        #expect(limitedObserver.recordedActivities.filter { $0 == .blocked(.resourceLimit) }.count == 3)
        #expect(limitedObserver.recordedHealth == [.resourceLimited(limit)])
        #expect(limited.server.requests.count == 4)
        #expect(limitedOutcome == .parked([nil], .success(.terminating)))
        #expect(endedOutcome == .endedFirst(.failure(.sessionEnded)))
        #expect(ended.server.requests.count == 1)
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

import FabricAPI
import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// The engine's loop over a scripted server (DC 6.3 steps 2, 4 and 6 and the failure table; 6.2, 6.8; backbone 2.3).
/// The script stands in for the server so each failure sequence is exact; backoff runs on a clock whose sleeps end at
/// once, so the delays are counted, not waited. Weaker oracle: the expected decisions are the design's tables.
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

        // Act
        let outcome = try await local.run(observer: observer, time: ImmediateClock().timeSource) {
            observer.recordedActivities.contains(.backingOff(.nonAdvancing(consecutive: 4)))
        }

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

        // Act
        let outcome = try await local.run(observer: observer, time: ImmediateClock().timeSource) {
            local.server.requests.count >= 7
        }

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

    /// `M_RESOURCE_LIMIT_EXCEEDED` blocks the engine with the resource-limit health and retries; a session that ended
    /// ends the loop with its typed exit.
    @Test func resourceLimitBlocksAndEndedSessionExits() async throws {
        // Arrange
        let limited = try await LocalEngine.make()
        limited.server.answer(since: nil, with: .failure(.rejected(.resourceLimitExceeded(adminContact: UserText("admin")), status: 403)))
        let ended = try await LocalEngine.make()
        ended.server.answer(since: nil, with: .failure(.authentication(.notSignedIn)))
        let limitedObserver = LoopObserver()
        let endedObserver = LoopObserver()

        // Act
        let limitedOutcome = try await limited.run(observer: limitedObserver, time: ImmediateClock().timeSource) {
            limited.server.requests.count >= 3
        }
        let endedOutcome = try await ended.run(observer: endedObserver, time: ImmediateClock().timeSource) {
            ended.server.requests.count >= 1
        }

        // Assert
        #expect(limitedObserver.recordedActivities.contains(.blocked(.resourceLimit)))
        #expect(limitedObserver.recordedHealth.first == .resourceLimited)
        #expect((try? limitedOutcome.get()) == .terminating)
        guard case .failure(let failure) = endedOutcome else {
            Issue.record("the loop did not end with the session")
            return
        }
        #expect(failure == .sessionEnded)
    }
}

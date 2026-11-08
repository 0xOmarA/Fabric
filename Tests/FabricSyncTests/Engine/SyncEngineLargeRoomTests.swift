import FabricCore
import FabricE2EE
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// Rooms larger than one transaction through the engine (backbone 2.1; DC 6.4 step 5a, 6.7; EI 1.14; attacks
/// R2-PERFORMANCE-01, R3-PERFORMANCE-06). The engine is given a lowered `SegmentBudget`, so a room of a few dozen
/// events takes the path a 40,000-member room takes under the standard budget (the budget's own values are pinned by
/// `ProductionBoundsTests`): state parts, each its own commit, and a final part. The bodies are synthetic, a weaker oracle
/// for server behaviour, exact for Fabric's bounds.
@Suite(.scratchDirectory)
struct SyncEngineLargeRoomTests {
    /// An incremental join of an encrypted room with 23 other members (its block carries `m.room.create`, so it is a
    /// complete snapshot, D24), under state parts of 5 events and room segments of 10: the reader's parts of the
    /// 29-event state array hold 0, 5, 5, 5, 5 and 3 other members (the first holds the room's non-member state, the
    /// last the own member event, which the final part applies), so EI tracks the other members 5, 5, 5, 5 and 3 at a
    /// time (the account's own user it tracks already), 24 users in all, and the member list is complete with 24
    /// joined members.
    @Test func encryptedJoinLargerThanAStatePartTracksMembersPartByPart() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        let room = "!big:example.org"
        let me = LocalEngine.me.rawValue
        let state = SyntheticSync.baseState(room: room, creator: "@m0_big_example.org:example.org", encrypted: true)
            + SyntheticSync.members(of: room, count: 23) + [SyntheticSync.ownJoin(of: room, user: me)]
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1")))
        let budget = try SegmentBudget(toDeviceEvents: 100, rooms: 100, events: 10, bytes: 128 * 1_024, partEvents: 5, partBytes: 512 * 1_024, receiptGroup: 500)
        try await local.apply(through: "s1", budget: budget)
        local.server.answer(
            since: "s1",
            with: .body(SyntheticSync.response(nextBatch: "s2", joined: [SyntheticSync.room(room, state: state, timeline: [SyntheticSync.message("$hello", sender: me, body: "hello")])])))
        let subscription = local.feed.subscribeToEveryCommit()

        // Act
        try await local.apply(through: "s2", budget: budget)
        let records = subscription.drain()
        let roomId = try RoomId(room)
        let tracked = try await local.read { snapshot throws(StoreFailure) in try snapshot.query(LocalTrackedCount.all, NoBindings()).first ?? 0 }
        let joined = try await local.read { snapshot throws(StoreFailure) in try snapshot.query(LocalJoinedCount.ofRoom, roomId.rawValue).first ?? 0 }
        let coverage = try await local.read { snapshot throws(StoreFailure) in try snapshot.query(LocalCoverage.ofRoom, roomId.rawValue).first }

        // Assert
        let trackedPerCommit = records.map { record in record.changes.scopes(of: .trust).filter { if case .user = $0 { true } else { false } }.count }
        let partials = records.filter { record in
            guard case .syncBatch(_, _, .partial, _) = record.origin else {
                return false
            }
            return true
        }
        #expect(trackedPerCommit.filter { $0 > 0 } == [5, 5, 5, 5, 3])
        #expect(partials.count == records.count - 1)
        #expect(tracked == 24)
        #expect(joined == 24)
        #expect(coverage == "2|2")
    }

    /// A room joined with a complete member list gets an incremental delta of 7 members, applied in state parts of 3;
    /// the engine is stopped after the first part committed (the list reads partial meanwhile) and a new engine
    /// requests the response again from the same `since`. The resumed store ends with the member coverage of a store
    /// that applied the delta uninterrupted: complete, since a delta's parts prove nothing new about coverage (DC 6.7).
    @Test func deltaStoppedBetweenStatePartsResumesWithReferenceMemberCoverage() async throws {
        // Arrange
        let script = PartedDeltaScript()
        let reference = try await LocalEngine.make()
        let interrupted = try await LocalEngine.make()
        script.install(on: reference.server)
        reference.server.answer(since: "s2", with: .body(script.delta(members: 7)))
        script.install(on: interrupted.server)
        try await reference.apply(through: "s3", budget: script.budget)
        try await interrupted.apply(through: "s2", budget: script.budget)
        interrupted.server.answer(since: "s2", with: .body(script.delta(members: 7)))

        // Act
        let killed = try await script.stopAfterFirstPart(interrupted)
        try await interrupted.apply(through: "s3", budget: script.budget)
        let expected = try await script.coverage(reference)
        let actual = try await script.coverage(interrupted)

        // Assert
        #expect(killed == PartedDeltaKill(position: "s2", coverage: "1|2", end: .endedFirst(.success(.terminating))))
        #expect(expected == "2|2")
        #expect(actual == expected)
        #expect(interrupted.server.requests.map(\.since?.rawValue) == [nil, "s1", "s2", "s2", "s2", "s3"])
    }

    /// The same stop after the first state part, but the response requested again from the same `since` now carries
    /// the room's delta whole (a server may answer a repeated request differently): the whole room's application
    /// still restores the member coverage the room had before the interrupted parts.
    @Test func deltaStoppedBetweenStatePartsThenDeliveredWholeRestoresMemberCoverage() async throws {
        // Arrange
        let script = PartedDeltaScript()
        let interrupted = try await LocalEngine.make()
        script.install(on: interrupted.server)
        try await interrupted.apply(through: "s2", budget: script.budget)
        interrupted.server.answer(since: "s2", with: .body(script.delta(members: 7)))
        let killed = try await script.stopAfterFirstPart(interrupted)

        // Act
        interrupted.server.answer(since: "s2", with: .body(script.delta(members: 2)))
        try await interrupted.apply(through: "s3", budget: script.budget)
        let actual = try await script.coverage(interrupted)

        // Assert
        #expect(killed == PartedDeltaKill(position: "s2", coverage: "1|2", end: .endedFirst(.success(.terminating))))
        #expect(actual == "2|2")
    }
}

/// The scripted responses of the parted-delta tests: an empty first response, the incremental join of an encrypted
/// room whose block carries `m.room.create` (complete member coverage, D24), then an incremental delta of new members,
/// under a budget whose room segments hold 6 events and whose state parts hold 3, so a delta of 7 members is applied in
/// parts and one of 2 whole.
struct PartedDeltaScript {
    /// The room.
    let room = "!parted:example.org"
    /// The lowered budget.
    let budget = try! SegmentBudget(toDeviceEvents: 100, rooms: 100, events: 6, bytes: 128 * 1_024, partEvents: 3, partBytes: 512 * 1_024, receiptGroup: 500)

    /// Answers `nil` with an empty response and `s1` with the join; `s2` is left to the test.
    func install(on server: ScriptedSyncServer) {
        let me = LocalEngine.me.rawValue
        let state =
            SyntheticSync.baseState(room: room, creator: me, encrypted: true) + SyntheticSync.members(of: room, count: 10)
            + [SyntheticSync.ownJoin(of: room, user: me)]
        let join = SyntheticSync.room(room, state: state, timeline: [SyntheticSync.message("$joined_parted", sender: me, body: "joined")])
        server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1")))
        server.answer(since: "s1", with: .body(SyntheticSync.response(nextBatch: "s2", joined: [join])))
    }

    /// The `s2` to `s3` response: `members` new joined members as a state delta, with one message. `guest`'s join,
    /// when given, precedes the message in the timeline and is missing from the state, as tuwunel's `state_after` that
    /// lags its own timeline (DC 6.10); `joinedCount`, when given, is the room summary's `m.joined_member_count`.
    func delta(members: Int, joinOnlyInTimeline guest: String? = nil, joinedCount: Int? = nil) -> [UInt8] {
        let me = LocalEngine.me.rawValue
        let joined = (0..<members).map { index in
            let user = "@new\(index):example.org"
            return SyntheticSync.state("$new_\(index)", type: "m.room.member", key: user, sender: user, content: #"{"membership":"join"}"#)
        }
        let guestJoin = guest.map { SyntheticSync.state("$guest_parted", type: "m.room.member", key: $0, sender: $0, content: #"{"membership":"join"}"#) }
        let timeline = (guestJoin.map { [$0] } ?? []) + [SyntheticSync.message("$after_parted", sender: me, body: "after")]
        let delta = SyntheticSync.room(room, state: joined, timeline: timeline, joinedCount: joinedCount)
        return SyntheticSync.response(nextBatch: "s3", joined: [delta])
    }

    /// Runs one engine over the delta and stops it after its unit 1 (the first state part) committed, as a terminating
    /// process stops at a unit boundary; returns the stored position and the room's coverage the stop left, and how
    /// the run ended (a stop that never fired lets the engine reach the end of the script and park instead).
    func stopAfterFirstPart(_ local: LocalEngine) async throws -> PartedDeltaKill {
        let stop = SyncStopSwitch()
        let killer = KillAfterUnit(unit: 1, stop: stop)
        let end = await local.start(local.parts(observer: killer, budget: budget), stop: stop).stopWhenScriptEnds()
        let position = try await local.read { snapshot throws(StoreFailure) in try EngineStore.position(snapshot) }
        return PartedDeltaKill(position: position, coverage: try await coverage(local), end: end)
    }

    /// The room's coverage codes, `member|state`.
    func coverage(_ local: LocalEngine) async throws -> String? {
        let roomId = try RoomId(room)
        return try await local.read { snapshot throws(StoreFailure) in try snapshot.query(LocalCoverage.ofRoom, roomId.rawValue).first }
    }
}

/// What a stop between state parts left.
struct PartedDeltaKill: Sendable, Equatable {
    /// The stored token's text.
    let position: String?
    /// The room's coverage codes, `member|state`.
    let coverage: String?
    /// How the stopped engine's run ended: by itself at the unit boundary, before any request parked.
    let end: LocalRunEnd
}

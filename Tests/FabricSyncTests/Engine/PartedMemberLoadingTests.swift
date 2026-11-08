import FabricAPI
import FabricCore
import FabricStore
@testable import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Testing

/// `sync.loadMembers` asked for while a stream delta of its room is being applied in state parts (DC 6.4 step 5a, 6.7,
/// 9.3): no whole member read is planned then, since the stored position is still the one before the delta and the
/// answer would be older than the member keys its earlier parts wrote. The loading waits until the response's last unit
/// stores the next position and reads then, so a member list the user opened, or a mention completion started, during
/// the parts still completes after them (the list asks only once).
///
/// The room is the lazily loaded one of `LoadMembersTests` (the skeleton carried the user's and Bob's member events, the
/// server lists 8 members). The response to `s2` brings it 7 new members under `PartedDeltaScript`'s budget, which
/// applies them in state parts of 3 before the unit of the room's final part, and then the join of another room, whose
/// state is applied in parts of its own after that unit, so the room's final part is not the response's last unit: the
/// last, which stores `s2`, is the other room's. The sync engine pauses after the room's first state part
/// (`sync.afterStatePart(1)`) and after its final part's unit (the second `sync.afterSegment`, after the head's). The
/// loading runs on an intent engine with clocks of its own and no other kind, so the sync engine's run sees none of its
/// waits and no other work the stream queued runs.
@Suite(.scratchDirectory)
struct PartedMemberLoadingTests {
    /// The joined room after the parted one.
    static let later = "!later:example.org"

    /// While the parts hold the room the loading waits at `awaitParts` and sends nothing, also after its wait's bound
    /// passes (it looks again and waits again); after the room's final part, with the position still `s1`, it still
    /// waits; once the last unit stores `s2` it reads `GET /members?at=s2` and completes the list.
    @Test func aLoadingAskedForDuringTheRoomsStatePartsCompletesTheListAfterThem() async throws {
        // Arrange
        let synced = try await LoadMembersTests.synced(members: 8)
        let local = synced.local
        let budget = PartedDeltaScript().budget
        local.server.answer(since: LoadMembersTests.token, with: .body(Self.response()))
        let time = ManualTimeSource()
        var kinds = IntentKindRegistry()
        try kinds.register(
            LoadMembersKind(
                sender: synced.server, account: local.fixture.store.account, paths: local.fixture.store.paths,
                parts: StatePartsWait(readers: local.readers, feed: local.feed, time: time.timeSource)))
        let engine = IntentEngine(
            writer: local.writer, readers: local.readers, feed: local.feed, kinds: kinds, conditions: AlwaysOnline(), time: time.timeSource, jitter: .none)
        let room = try RoomId(LoadMembersTests.room)
        let creator = IntentCreator(kinds: kinds)
        let afterFirstPart = CrashPause()
        let afterFinalPart = CrashPause()
        let rules = [
            CrashScopeRule(name: "sync.afterStatePart", match: .index(1), action: .pause(afterFirstPart)),
            CrashScopeRule(name: "sync.afterSegment", match: .occurrence(2), action: .pause(afterFinalPart)),
        ]

        // Act
        let observed = try await CrashPoints.withRules(rules, world: local.fixture.rootURL) { _ async throws -> PartedLoading in
            let run = local.start(budget: budget)
            _ = await afterFirstPart.arrival()
            let duringParts = try await Self.parts(local)
            let id = try await SchemaFixture.write(local.writer) { txn throws(StoreFailure) in
                try LoadMembersKind.enqueue(room, source: .internalWork, trace: TraceID.random(), creator: creator, in: &txn)
            }
            let watch = await engine.watch(id)
            _ = try await engine.runUntilQuiescent()
            let waiting = try await Self.step(of: id, local)
            await time.advance(by: StatePartsWait.bound)
            _ = try await engine.runUntilQuiescent()
            let afterTheBound = try await Self.step(of: id, local)
            let readsDuringParts = synced.server.ats
            afterFirstPart.release()
            _ = await afterFinalPart.arrival()
            let afterParts = try await Self.parts(local)
            _ = try await engine.runUntilQuiescent()
            let beforeThePosition = try await Self.step(of: id, local)
            let readsBeforeThePosition = synced.server.ats
            afterFinalPart.release()
            try await run.stop(whenParkedFrom: "s2")
            _ = try await engine.runUntilQuiescent()
            return PartedLoading(
                duringParts: duringParts, waiting: waiting, afterTheBound: afterTheBound, readsDuringParts: readsDuringParts,
                afterParts: afterParts, beforeThePosition: beforeThePosition, readsBeforeThePosition: readsBeforeThePosition,
                outcome: watch.settled, reads: synced.server.ats, coverage: try await synced.coverage())
        }
        await engine.stop()

        // Assert
        let awaitParts = LoadMembersStep.awaitParts.rawValue
        #expect(observed.duringParts == PartsReading(applying: true, position: "s1"))
        #expect(observed.waiting == awaitParts)
        #expect(observed.afterTheBound == awaitParts)
        #expect(observed.readsDuringParts == [])
        #expect(observed.afterParts == PartsReading(applying: false, position: "s1"))
        #expect(observed.beforeThePosition == awaitParts)
        #expect(observed.readsBeforeThePosition == [])
        #expect(observed.outcome == .succeeded || observed.outcome == .removed)
        #expect(observed.reads == ["s2"])
        #expect(observed.coverage == MemberCoverage.complete.rawValue)
    }

    /// The `s1` to `s2` response: 7 new joined members of the parted room as a state delta, with one message, then the
    /// join of `later` with its whole state, whose 5 events are applied in parts of their own.
    private static func response() -> [UInt8] {
        let me = LocalEngine.me.rawValue
        let joined = (0..<7).map { index in
            let user = "@new\(index):example.org"
            return SyntheticSync.state("$new_\(index)", type: "m.room.member", key: user, sender: user, content: #"{"membership":"join"}"#)
        }
        let parted = SyntheticSync.room(
            LoadMembersTests.room, state: joined, timeline: [SyntheticSync.message("$after_parts", sender: LoadMembersTests.bob, body: "after")])
        let later = SyntheticSync.room(
            Self.later, state: SyntheticSync.baseState(room: Self.later, creator: me, encrypted: false) + [SyntheticSync.ownJoin(of: Self.later, user: me)],
            timeline: [SyntheticSync.message("$later_hello", sender: me, body: "hello")])
        return SyntheticSync.response(nextBatch: "s2", joined: [parted, later])
    }

    /// Whether the parted room's delta is being applied in state parts, and the stored token.
    private static func parts(_ local: LocalEngine) async throws -> PartsReading {
        let room = try RoomId(LoadMembersTests.room)
        return try await local.read { snapshot throws(StoreFailure) -> PartsReading in
            guard case .interned(let nid) = try snapshot.lookup(room) else {
                return PartsReading(applying: false, position: try EngineStore.position(snapshot))
            }
            return PartsReading(applying: try PartsCoverageStore.holds(nid: nid, in: snapshot), position: try EngineStore.position(snapshot))
        }
    }

    /// The step the intent is at, `nil` once its row is gone.
    private static func step(of id: IntentID, _ local: LocalEngine) async throws -> String? {
        try await local.read { snapshot throws(StoreFailure) -> String? in
            guard case .found(let header) = try IntentRecords.header(of: id, in: snapshot) else {
                return nil
            }
            return header.step
        }
    }
}

/// What one snapshot showed of the parted room's state parts.
private struct PartsReading: Sendable, Equatable {
    /// Whether `room_parts_coverage` holds the room.
    let applying: Bool
    /// The stored token's text.
    let position: String?
}

/// What the test saw at each pause.
private struct PartedLoading: Sendable {
    /// The parts after the first one.
    let duringParts: PartsReading
    /// The loading's step once its engine was quiescent.
    let waiting: String?
    /// Its step after its wait's bound passed.
    let afterTheBound: String?
    /// The reads sent while the parts held the room.
    let readsDuringParts: [String]
    /// The parts after the room's final part.
    let afterParts: PartsReading
    /// The loading's step then.
    let beforeThePosition: String?
    /// The reads sent by then.
    let readsBeforeThePosition: [String]
    /// The loading's outcome once the response was applied.
    let outcome: IntentOutcome?
    /// The reads sent by then.
    let reads: [String]
    /// The room's `member_coverage` code then.
    let coverage: Int64?
}

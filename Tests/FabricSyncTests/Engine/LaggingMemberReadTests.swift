import FabricAPI
import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Testing

/// A whole member list read planned before a delta whose `state_after` lagged its own timeline (DC 6.7, 6.10): the read
/// is answered at the position stored when it was planned, where tuwunel answers `/members?at=` with the state before
/// the guest's join, and the delta marks the list partial again at its own commit. The answer of `sync.loadMembers` or
/// `sync.resolveSenders` then never completes the list without the guest; the read plans again, at the new position.
///
/// The room is the lazily loaded one of `LoadMembersTests` (8 members on the server, the user's and Bob's in the store).
@Suite(.scratchDirectory)
struct LaggingMemberReadTests {
    /// The guest who joins.
    static let guest = "@guest:example.org"

    /// A loading planned at `s1`; the delta to `s2` carries the guest's join only in its timeline; the answer, which lacks
    /// the guest, is not written and the loading plans again, now at `s2`, and that read completes the list.
    @Test func aLoadingPlannedBeforeALaggingJoinPlansAgainAtTheNewPosition() async throws {
        // Arrange
        let synced = try await LoadMembersTests.synced(members: 8)
        let kind = synced.kind(limits: .standard)
        let early = try await synced.planned(by: kind)
        try await Self.streamGuestJoinOnlyInTheTimeline(synced.local, since: LoadMembersTests.token, next: "s2")
        _ = try await kind.runRemote(.fetchMembers, early, trace: TraceID.random())
        let earlyAnswer = try await synced.recorded(.spilled, early, by: kind)

        // Act
        let refused = try await synced.runLocal(.applyMembers, earlyAnswer, by: kind)
        let refusedCoverage = try await synced.coverage()
        let refusedMembers = try await synced.memberCount()
        let late = try await synced.planned(by: kind)
        _ = try await kind.runRemote(.fetchMembers, late, trace: TraceID.random())
        let lateAnswer = try await synced.recorded(.spilled, late, by: kind)
        let applied = try await synced.runLocal(.applyMembers, lateAnswer, by: kind)
        let appliedCoverage = try await synced.coverage()

        // Assert
        guard case .next(.plan, let replanned) = refused, case .next(.discardSpill, _) = applied else {
            Issue.record("the answers went elsewhere: \(refused), \(applied)")
            return
        }
        #expect(replanned.progress == .planning)
        #expect(refusedCoverage == MemberCoverage.partial.rawValue)
        #expect(refusedMembers == 2)
        #expect(synced.server.ats == [LoadMembersTests.token, "s2"])
        #expect(appliedCoverage == MemberCoverage.complete.rawValue)
    }

    /// A sender resolution of the same room (its joined-count hint, 8, is under 500, so it reads the whole list) planned
    /// at `s2` for a message from a member the skeleton did not carry; the delta to `s3` carries the guest's join only in
    /// its timeline; the answer is not written and the resolution plans again, and its next read completes the list.
    @Test func aSenderResolutionPlannedBeforeALaggingJoinPlansAgain() async throws {
        // Arrange
        let synced = try await LoadMembersTests.synced(members: 8)
        let room = try RoomId(LoadMembersTests.room)
        let message = SyntheticSync.message("$from_m3", sender: "@m3:example.org", body: "hi")
        synced.local.server.answer(
            since: LoadMembersTests.token,
            with: .body(SyntheticSync.response(nextBatch: "s2", joined: [SyntheticSync.room(LoadMembersTests.room, state: [], timeline: [message])])))
        try await synced.local.apply(through: "s2")
        let kind = ResolveSendersKind(sender: synced.server, account: synced.local.fixture.store.account)
        let early = try await Self.planned(kind, room: room, synced)
        try await Self.streamGuestJoinOnlyInTheTimeline(synced.local, since: "s2", next: "s3")
        let earlyAnswer = try await kind.runRemote(.fetchMembers, early, trace: TraceID.random())

        // Act
        let refused = try await SchemaFixture.write(synced.local.writer) { txn throws(StoreFailure) in
            try kind.record(.fetchMembers, earlyAnswer, early, in: &txn)
        }
        let refusedCoverage = try await synced.coverage()
        let late = try await Self.planned(kind, room: room, synced)
        let lateAnswer = try await kind.runRemote(.fetchMembers, late, trace: TraceID.random())
        _ = try await SchemaFixture.write(synced.local.writer) { txn throws(StoreFailure) in try kind.record(.fetchMembers, lateAnswer, late, in: &txn) }
        let appliedCoverage = try await synced.coverage()

        // Assert
        guard case .next(.plan, let replanned) = refused else {
            Issue.record("the answer went elsewhere: \(refused)")
            return
        }
        #expect(replanned.progress == .planning)
        #expect(refusedCoverage == MemberCoverage.partial.rawValue)
        #expect(synced.server.ats == ["s2", "s3"])
        #expect(appliedCoverage == MemberCoverage.complete.rawValue)
    }

    /// The payload after the resolution's `plan`, which must go on to the whole list read.
    private static func planned(_ kind: ResolveSendersKind, room: RoomId, _ synced: SyncedRoom) async throws -> ResolveSendersPayload {
        let result = try await SchemaFixture.write(synced.local.writer) { txn throws(StoreFailure) in
            try kind.runLocal(.plan, ResolveSendersPayload(room: room, progress: .planning), in: &txn)
        }
        guard case .next(.fetchMembers, let payload) = result else {
            throw SyncedRoomError.unexpected("plan: \(result)")
        }
        return payload
    }

    /// Applies the stream's delta from `since` to `next`: the guest's join in the room's timeline and a `state_after`
    /// without it.
    private static func streamGuestJoinOnlyInTheTimeline(_ local: LocalEngine, since: String, next: String) async throws {
        let join = SyntheticSync.state("$guest_join", type: "m.room.member", key: Self.guest, sender: Self.guest, content: #"{"membership":"join"}"#)
        local.server.answer(
            since: since, with: .body(SyntheticSync.response(nextBatch: next, joined: [SyntheticSync.room(LoadMembersTests.room, state: [], timeline: [join])])))
        try await local.apply(through: next)
    }
}

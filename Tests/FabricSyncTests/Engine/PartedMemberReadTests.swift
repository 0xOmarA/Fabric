import FabricAPI
import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
@testable import FabricSync
import FabricTestScratchTesting
import Testing

/// A whole member list read and a stream delta of its room applied in state parts (DC 6.4 step 5a, 6.7): while the parts
/// are applied the stored position is still the one before the response, so a read planned then would be answered there,
/// older than the member keys the delta's earlier parts wrote, while its plan comes after their commits, so the stream-wins
/// rule would keep none of them. No such read is planned, and the final part writes the coverage it restores at its own
/// commit, so an answer planned before it never completes the list after it.
///
/// The room is `PartedDeltaScript`'s (10 members and the account, its list complete); the delta to `s3` carries the leave
/// of member 3 first, so the first state part writes it, then 7 joins. The engine pauses after that first part
/// (`sync.afterStatePart(1)`) and then goes on to the end of the response.
@Suite(.scratchDirectory)
struct PartedMemberReadTests {
    /// The member who leaves in the delta's first part.
    static let leaving = "@m3_parted_example.org:example.org"

    /// Between the parts no whole member read is planned (`MemberFetchPlan.planned`, which `sync.loadMembers` and
    /// `sync.resolveSenders` plan with, finds none); once the response is applied, one is planned at `s3`.
    @Test func noWholeMemberReadIsPlannedWhileTheRoomsDeltaIsAppliedInParts() async throws {
        // Arrange
        let script = PartedDeltaScript()
        let local = try await LocalEngine.make()
        script.install(on: local.server)
        try await local.apply(through: "s2", budget: script.budget)
        local.server.answer(since: "s2", with: .body(Self.delta(script)))

        // Act
        let between = try await Self.pausedAfterFirstPart(local, script: script) { try await Self.plannedRead(script, local) }
        let after = try await Self.plannedRead(script, local)

        // Assert
        #expect(between == .none)
        #expect(after == .planned(at: "s3"))
    }

    /// A read planned between the parts (as no build plans it now) is answered with the room's members at `s2`, member 3
    /// joined, after the final part: the final part restored the complete list at its own commit, after the plan, so the
    /// answer is refused, member 3 stays gone and 17 members are joined.
    @Test func anAnswerPlannedBeforeTheFinalPartIsRefusedAfterIt() async throws {
        // Arrange
        let script = PartedDeltaScript()
        let local = try await LocalEngine.make()
        script.install(on: local.server)
        try await local.apply(through: "s2", budget: script.budget)
        local.server.answer(since: "s2", with: .body(Self.delta(script)))
        let fetch = try await Self.pausedAfterFirstPart(local, script: script) { try await Self.plan(script, local) }

        // Act
        try await Self.answer(fetch, script: script, local)
        let coverage = try await script.coverage(local)
        let joined = try await Self.joinedMembers(script, local)

        // Assert
        #expect(coverage == "2|2")
        #expect(joined == 17)
    }

    /// Applies the delta with the engine paused after its first state part, where `body` runs; then lets the engine apply
    /// the rest of the response and stops it at its request from `s3`. Returns what `body` returned.
    private static func pausedAfterFirstPart<Value: Sendable>(
        _ local: LocalEngine, script: PartedDeltaScript, body: @Sendable () async throws -> Value
    ) async throws -> Value {
        let pause = CrashPause()
        let rule = CrashScopeRule(name: "sync.afterStatePart", match: .index(1), action: .pause(pause))
        return try await CrashPoints.withRules([rule], world: local.fixture.rootURL) { _ async throws -> Value in
            let run = local.start(budget: script.budget)
            _ = await pause.arrival()
            let value = try await body()
            pause.release()
            try await run.stop(whenParkedFrom: "s3")
            return value
        }
    }

    /// The whole member read `MemberFetchPlan.planned` gives for the room now.
    private static func plannedRead(_ script: PartedDeltaScript, _ local: LocalEngine) async throws -> PlannedRead {
        let room = try RoomId(script.room)
        return try await SchemaFixture.write(local.writer) { txn throws(StoreFailure) -> PlannedRead in
            guard let plan = try MemberFetchPlan.planned(try txn.intern(room), in: txn) else {
                return .none
            }
            return .planned(at: plan.at?.rawValue)
        }
    }

    /// A member read of the room planned now: the room's epochs and the commit of the planning transaction.
    private static func plan(_ script: PartedDeltaScript, _ local: LocalEngine) async throws -> MemberFetch {
        let room = try RoomId(script.room)
        return try await SchemaFixture.write(local.writer) { txn throws(StoreFailure) -> MemberFetch in
            guard let capture = try MemberCapture.read(try txn.intern(room), in: txn) else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the room has no metadata"))
            }
            return MemberFetch(at: nil, issuedAt: try PendingCommit.read(in: txn), capture: capture)
        }
    }

    /// Records the answer of `fetch` as a send's `fetchMembers` step does: the room's members at `s2`, member 3 joined.
    private static func answer(_ fetch: MemberFetch, script: PartedDeltaScript, _ local: LocalEngine) async throws {
        let room = try RoomId(script.room)
        let members = SyntheticSync.members(of: script.room, count: 10) + [SyntheticSync.ownJoin(of: script.room, user: LocalEngine.me.rawValue)]
        let events = try members.map { json in
            ReceivedEvent(event: TimelineEvent.decode(try JSONDocument.parse(Array(json.utf8)).root, room: .container(room)))
        }
        try await SchemaFixture.write(local.writer) { txn throws(StoreFailure) in
            try MemberListApply.apply(events, room: room, fetch: fetch, in: &txn)
        }
    }

    /// The `s2` to `s3` response: member 3's leave, then 7 new members, as a state delta with one message.
    private static func delta(_ script: PartedDeltaScript) -> [UInt8] {
        let leave = SyntheticSync.state("$m3_left", type: "m.room.member", key: leaving, sender: leaving, content: #"{"membership":"leave"}"#)
        let joins = (0..<7).map { index in
            let user = "@new\(index):example.org"
            return SyntheticSync.state("$new_\(index)", type: "m.room.member", key: user, sender: user, content: #"{"membership":"join"}"#)
        }
        let room = SyntheticSync.room(
            script.room, state: [leave] + joins, timeline: [SyntheticSync.message("$after_parted", sender: LocalEngine.me.rawValue, body: "after")])
        return SyntheticSync.response(nextBatch: "s3", joined: [room])
    }

    /// The joined members the store holds in the room.
    private static func joinedMembers(_ script: PartedDeltaScript, _ local: LocalEngine) async throws -> Int64 {
        let room = try RoomId(script.room)
        return try await local.read { snapshot throws(StoreFailure) in try snapshot.query(LocalJoinedCount.ofRoom, room.rawValue).first ?? 0 }
    }
}

/// What `MemberFetchPlan.planned` gave.
private enum PlannedRead: Sendable, Equatable {
    /// No read.
    case none
    /// A read at the stored token's text.
    case planned(at: String?)
}

import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// A `state_after` block that lags its own timeline (DC 6.10): tuwunel releases a member event's stream position and
/// wakes long polls when it appends the event, and moves the room's current state to it only afterwards, so a sync
/// answered in between carries the event in its timeline and takes `state_after` from the state before it. The block
/// stays the room's state, and a complete member list it leaves a member event out of becomes partial, so an encrypted
/// send fetches the members before it shares a key instead of leaving out the member who joined.
@Suite(.scratchDirectory)
struct LaggingStateAfterTests {
    /// Bob's join in both the timeline and the block leaves the list complete; Carol's join in the timeline of a delta
    /// whose block lacks it marks the list partial, and Carol's key stays absent from the state, which the block decides.
    @Test func aStateAfterWithoutItsTimelinesJoinMarksTheMemberListPartial() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(try RoomEvents.baseRoom(encryption: true))))
        let joined = Completeness.complete(asOf: try await harness.commit())
        let bob = try Self.join("@bob:example.org", id: "$bob")
        let carol = try Self.join("@carol:example.org", id: "$carol")

        // Act
        try await harness.apply(try RoomEvents.join(RoomEvents.after([bob]), timeline: [bob]))
        let reflected = try await harness.meta(RoomEvents.room)
        try await harness.apply(try RoomEvents.join(RoomEvents.after([]), timeline: [carol]))
        let lagging = try await harness.meta(RoomEvents.room)
        let rows = try await harness.stateRows(RoomEvents.room)

        // Assert
        guard case .known(let kept) = reflected, case .known(let lowered) = lagging else {
            Issue.record("the room has no metadata: \(reflected), \(lagging)")
            return
        }
        #expect(kept.memberCoverage == joined)
        #expect(lowered.memberCoverage == .partial(.partialData))
        #expect(rows.contains("m.room.member|@bob:example.org -> $bob valid streamDelta"))
        #expect(!rows.contains { $0.hasPrefix("m.room.member|@carol:example.org") })
    }

    /// The timeline carries Alice's leave while the block still holds her earlier join, as the same server sends a
    /// rejoin's or a leave's block: the list becomes partial, and Alice's key keeps the block's event.
    @Test func aStateAfterHoldingAnEarlierEventOfTheKeyMarksTheMemberListPartial() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(try RoomEvents.baseRoom(encryption: true))))
        let earlier = try RoomEvents.state("m.room.member", "@alice:example.org", #"{"membership":"join","displayname":"Alice"}"#, id: "$alice")
        let left = try RoomEvents.state("m.room.member", "@alice:example.org", #"{"membership":"leave"}"#, id: "$aliceLeft")

        // Act
        try await harness.apply(try RoomEvents.join(RoomEvents.after([earlier]), timeline: [left]))
        let presence = try await harness.meta(RoomEvents.room)
        let rows = try await harness.stateRows(RoomEvents.room)

        // Assert
        guard case .known(let meta) = presence else {
            Issue.record("the room has no metadata: \(presence)")
            return
        }
        #expect(meta.memberCoverage == .partial(.partialData))
        #expect(rows.contains("m.room.member|@alice:example.org -> $alice valid streamDelta"))
    }

    /// The account's own member event outside the block leaves the list complete: the own membership has its own read
    /// back when the section contradicts it (DC 9.1), and the account is a member of every list it reads.
    @Test func theOwnMemberEventOutsideTheBlockLeavesTheListComplete() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(try RoomEvents.baseRoom(encryption: true))))
        let joined = Completeness.complete(asOf: try await harness.commit())
        let renamed = try RoomEvents.state(
            "m.room.member", "@me:example.org", #"{"membership":"join","displayname":"Renamed"}"#, id: "$meRenamed", sender: "@me:example.org")

        // Act
        try await harness.apply(try RoomEvents.join(RoomEvents.after([]), timeline: [renamed]))
        let presence = try await harness.meta(RoomEvents.room)

        // Assert
        guard case .known(let meta) = presence else {
            Issue.record("the room has no metadata: \(presence)")
            return
        }
        #expect(meta.memberCoverage == joined)
    }

    /// A complete snapshot applied in state parts: the final part's block holds only the account's own member event,
    /// and its timeline carries Alice's new join, which an earlier part wrote to her key. The final part leaves the list
    /// complete: the stored key holds the timeline's event.
    @Test func aFinalPartWhoseTimelinesMemberAnEarlierPartWroteLeavesTheListComplete() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(try RoomEvents.baseRoom(encryption: true))))
        let scope = SnapshotScope.complete(types: StateTypeSelection(types: .all, members: .complete))
        let nonMember = try RoomEvents.baseRoom(encryption: true).filter { !["$alice", "$me"].contains($0.eventIdText) }
        let alice = try RoomEvents.state("m.room.member", "@alice:example.org", #"{"membership":"join"}"#, id: "$alice2")
        let parts = [
            RoomStatePart(room: RoomEvents.room, membership: .join, index: 0, events: .roomState(nonMember), othersReceipts: []),
            RoomStatePart(room: RoomEvents.room, membership: .join, index: 1, events: .roomState([alice]), othersReceipts: []),
        ]
        let final = try RoomEvents.join(
            .after(
                StateBlock(
                    events: [try RoomEvents.state("m.room.member", "@me:example.org", #"{"membership":"join"}"#, id: "$me2", sender: "@me:example.org")]),
                scope: scope), timeline: [alice])

        // Act
        try await harness.apply(parts[0], scope: scope)
        try await harness.apply(parts[1], scope: scope)
        try await harness.apply(final)
        let presence = try await harness.meta(RoomEvents.room)
        let commit = try await harness.commit()

        // Assert
        guard case .known(let meta) = presence else {
            Issue.record("the room has no metadata: \(presence)")
            return
        }
        #expect(meta.memberCoverage == .complete(asOf: commit))
    }

    /// The final part of a delta applied in state parts finds the list partial, which its first part marked, and still
    /// reports what the delta shows of it, which decides the coverage the engine restores from before the parts
    /// (DC 6.7): Bob's join in the timeline, which the first part wrote to his key, is `consistent`; Carol's, which no
    /// part wrote, is `stale`. Neither final part writes coverage, so the list stays partial.
    @Test func aFinalPartReportsATimelineJoinNoPartWroteWhileTheListIsPartial() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(try RoomEvents.baseRoom(encryption: true))))
        let bob = try Self.join("@bob:example.org", id: "$bob")
        let carol = try Self.join("@carol:example.org", id: "$carol")
        let dave = try Self.join("@dave:example.org", id: "$dave")

        // Act
        _ = try await harness.apply(RoomStatePart(room: RoomEvents.room, membership: .join, index: 0, events: .roomState([bob]), othersReceipts: []), scope: .delta)
        let written = try await harness.apply(try RoomEvents.join(RoomEvents.after([]), timeline: [bob]))
        _ = try await harness.apply(RoomStatePart(room: RoomEvents.room, membership: .join, index: 0, events: .roomState([dave]), othersReceipts: []), scope: .delta)
        let lagging = try await harness.apply(try RoomEvents.join(RoomEvents.after([]), timeline: [carol]))
        let presence = try await harness.meta(RoomEvents.room)

        // Assert
        guard case .known(let meta) = presence else {
            Issue.record("the room has no metadata: \(presence)")
            return
        }
        #expect(written.memberList == .consistent)
        #expect(lagging.memberList == .stale)
        #expect(meta.memberCoverage == .partial(.partialData))
    }

    /// The join of `user`, sent by `user`.
    private static func join(_ user: String, id: String) throws -> Decoded<TimelineEvent> {
        try RoomEvents.state("m.room.member", user, #"{"membership":"join"}"#, id: id, sender: user)
    }
}

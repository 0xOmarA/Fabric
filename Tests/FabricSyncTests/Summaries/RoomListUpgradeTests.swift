import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// The room list across upgrade links that arrive in separate commits (DC 9.8): a room's entry depends on its
/// successor's membership and on the successor chain, so a change to one room must rewrite the rooms whose
/// successor it is and the other rooms of a loop through it. Weaker oracle: the expected rows follow the
/// design's rules, and the audit compares every stored entry with a rebuild.
@Suite(.scratchDirectory)
struct RoomListUpgradeTests {
    /// A two-room tombstone loop whose second link arrives in a later sync keeps exactly the room with the
    /// higher room ID, although the lower room is the only one the second sync touches.
    @Test func tombstoneLoopAcrossTwoSyncsKeepsTheHigherRoom() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let higher = RoomID.make("zeta")
        let lower = RoomID.make("alpha")
        try await fixture.join(lower, state: try SummaryState.room(lower))
        try await fixture.join(higher, state: try SummaryState.room(higher))
        try await fixture.state(higher, [try Self.tombstone(in: higher, to: lower)])
        let afterFirstLink = try await fixture.list().map(\.room)

        // Act
        try await fixture.state(lower, [try Self.tombstone(in: lower, to: higher)])
        let rows = try await fixture.list().map(\.room)
        let mismatches = try await fixture.audit([higher, lower])

        // Assert
        #expect(afterFirstLink == [lower])
        #expect(rows == [higher])
        #expect(mismatches.isEmpty)
    }

    /// A three-room tombstone loop closed by a third sync keeps exactly the room with the highest room ID,
    /// which is neither the room the last sync touched nor that room's direct predecessor.
    @Test func tombstoneLoopOfThreeAcrossThreeSyncsKeepsTheHighestRoom() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let highest = RoomID.make("zeta")
        let middle = RoomID.make("mu")
        let lowest = RoomID.make("alpha")
        for room in [highest, middle, lowest] {
            try await fixture.join(room, state: try SummaryState.room(room))
        }
        try await fixture.state(highest, [try Self.tombstone(in: highest, to: middle)])
        try await fixture.state(middle, [try Self.tombstone(in: middle, to: lowest)])
        let beforeClosing = try await fixture.list().map(\.room)

        // Act
        try await fixture.state(lowest, [try Self.tombstone(in: lowest, to: highest)])
        let rows = try await fixture.list().map(\.room)
        let mismatches = try await fixture.audit([highest, middle, lowest])

        // Assert
        #expect(beforeClosing == [lowest])
        #expect(rows == [highest])
        #expect(mismatches.isEmpty)
    }

    /// A predecessor named only by its own tombstone (the successor's create event names no predecessor)
    /// returns to the list when the user leaves the successor, since its successor is no longer joined.
    @Test func leavingSuccessorNamedOnlyByTombstoneRelistsThePredecessor() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let old = RoomID.make("old")
        let new = RoomID.make("new")
        try await fixture.join(new, state: try SummaryState.room(new))
        try await fixture.join(old, state: try SummaryState.room(old, extra: [try Self.tombstone(in: old, to: new)]))
        let whileJoined = try await fixture.list().map(\.room)

        // Act
        try await fixture.leave(new, [try SummaryState.member(TestMember("@me:example.org", "leave"), in: new)])
        let rows = try await fixture.list().map(\.room)
        let mismatches = try await fixture.audit([old, new])

        // Assert
        #expect(whileJoined == [new])
        #expect(rows == [old])
        #expect(mismatches.isEmpty)
    }

    /// A valid tombstone of `room` naming `replacement`.
    private static func tombstone(in room: RoomId, to replacement: RoomId) throws -> Decoded<TimelineEvent> {
        try SummaryState.event("m.room.tombstone", "", #"{"body":"moved","replacement_room":"\#(replacement.rawValue)"}"#, in: room)
    }
}

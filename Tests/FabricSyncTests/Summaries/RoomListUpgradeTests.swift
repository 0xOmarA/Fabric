import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// The room list across upgrade links that arrive in separate commits (DC 9.8): a room's entry depends on its
/// successor's membership and on the successor chain, so a change to one room must rewrite every room whose
/// chain reaches it, including the rest of a loop it closes or breaks. Weaker oracle: the expected rows follow the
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

    /// A three-room loop broken at its lowest room, whose new tombstone names an unknown room, keeps only that
    /// room: the highest room, which held the entry, is superseded by its joined successor again although
    /// it is neither the room the sync touched nor that room's direct predecessor.
    @Test func tombstoneLoopOfThreeBrokenAtLowestRoomListsOnlyThatRoom() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let highest = RoomID.make("zeta")
        let middle = RoomID.make("mu")
        let lowest = RoomID.make("alpha")
        let unknown = RoomID.make("omega")
        for room in [highest, middle, lowest] {
            try await fixture.join(room, state: try SummaryState.room(room))
        }
        try await fixture.state(highest, [try Self.tombstone(in: highest, to: middle)])
        try await fixture.state(middle, [try Self.tombstone(in: middle, to: lowest)])
        try await fixture.state(lowest, [try Self.tombstone(in: lowest, to: highest)])
        let whileLooped = try await fixture.list().map(\.room)

        // Act
        try await fixture.state(lowest, [try Self.replacementTombstone(in: lowest, to: unknown)])
        let rows = try await fixture.list().map(\.room)
        let mismatches = try await fixture.audit([highest, middle, lowest])

        // Assert
        #expect(whileLooped == [highest])
        #expect(rows == [lowest])
        #expect(mismatches.isEmpty)
    }

    /// A four-room loop broken at the room two links downstream of the highest room keeps only the broken
    /// room, so every room of the old loop upstream of the change is re-evaluated, not only its direct
    /// predecessor.
    @Test func tombstoneLoopOfFourBrokenTwoLinksBelowHighestListsOnlyTheBrokenRoom() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let highest = RoomID.make("zeta")
        let second = RoomID.make("mu")
        let third = RoomID.make("kappa")
        let fourth = RoomID.make("alpha")
        let unknown = RoomID.make("omega")
        for room in [highest, second, third, fourth] {
            try await fixture.join(room, state: try SummaryState.room(room))
        }
        try await fixture.state(highest, [try Self.tombstone(in: highest, to: second)])
        try await fixture.state(second, [try Self.tombstone(in: second, to: third)])
        try await fixture.state(third, [try Self.tombstone(in: third, to: fourth)])
        try await fixture.state(fourth, [try Self.tombstone(in: fourth, to: highest)])
        let whileLooped = try await fixture.list().map(\.room)

        // Act
        try await fixture.state(third, [try Self.replacementTombstone(in: third, to: unknown)])
        let rows = try await fixture.list().map(\.room)
        let mismatches = try await fixture.audit([highest, second, third, fourth])

        // Assert
        #expect(whileLooped == [highest])
        #expect(rows == [third])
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

    /// A later tombstone of `room` naming `replacement`, with an event ID of its own so that it replaces the
    /// room's first tombstone instead of being taken for a repeat of it.
    private static func replacementTombstone(in room: RoomId, to replacement: RoomId) throws -> Decoded<TimelineEvent> {
        let id = "$\(localpart(room))_tombstone_to_\(localpart(replacement))"
        return try RoomEvents.decode(
            """
            {"event_id":"\(id)","type":"m.room.tombstone","state_key":"","sender":"@alice:example.org",\
            "origin_server_ts":1700000001000,"content":{"body":"moved again","replacement_room":"\(replacement.rawValue)"}}
            """, in: room)
    }

    /// The localpart of a room ID, which keeps event IDs built from it unique per room.
    private static func localpart(_ room: RoomId) -> String {
        String(room.rawValue.dropFirst().prefix { $0 != ":" })
    }
}

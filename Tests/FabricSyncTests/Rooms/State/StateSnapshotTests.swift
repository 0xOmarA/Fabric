import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// Snapshots fetched outside the stream, state parts of oversized rooms and per-item isolation (DC 6.4 step
/// 5a, 6.5, 6.6, 6.9).
@Suite(.scratchDirectory)
struct StateSnapshotTests {
    /// A snapshot whose request was issued before the stream wrote a key keeps the stream's value and does not
    /// delete stream keys it lacks; keys written before its request take its values (DC 6.5 "Stream wins").
    /// A complete snapshot that leaves out the room's `m.room.create` keeps the stored one, whatever else it deletes:
    /// the create event never changes, so its absence is the server's omission. Synapse 1.165 leaves it out of the
    /// timeline and of `state_after` of every room version 12 room when the `/sync` filter names rooms (its filter reads
    /// the event's `room_id`, which a v12 create event has none of), and Fabric's per-room snapshot names them; deleting
    /// the key turned spaces into rooms and dropped the room's version and creators.
    @Test func completeSnapshotWithoutTheCreateEventKeepsTheStoredOne() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(try RoomEvents.baseRoom())))
        let withoutCreate = try RoomEvents.baseRoom().filter { $0.eventIdText != "$create" && $0.eventIdText != "$custom" }

        // Act
        try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(withoutCreate)))
        let rows = try await harness.stateRows(RoomEvents.room)

        // Assert
        #expect(rows.contains { $0.hasPrefix("m.room.create| -> $create ") })
        #expect(!rows.contains { $0.hasPrefix("org.example.custom|") })
    }

    @Test func streamWinsKeepsNewerStreamKeysAgainstAFetchedSnapshot() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(try RoomEvents.baseRoom())))
        let issued = try await harness.commit()
        try await harness.apply(
            try RoomEvents.join(
                RoomEvents.after([
                    try RoomEvents.state("m.room.topic", "", #"{"topic":"From the stream"}"#, id: "$streamTopic"),
                    try RoomEvents.state("org.example.fresh", "", #"{"v":2}"#, id: "$fresh"),
                ])))
        let chunk = try RoomEvents.join(
            RoomEvents.fullSnapshot(
                try RoomEvents.baseRoom().filter { $0.eventIdText != "$topic" && $0.eventIdText != "$custom" }
                    + [
                        try RoomEvents.state("m.room.topic", "", #"{"topic":"Stale"}"#, id: "$staleTopic"),
                        try RoomEvents.state("m.room.name", "", #"{"name":"Chunk"}"#, id: "$chunkName"),
                    ]))

        // Act
        let outcome = try await harness.apply(chunk, from: .fetchedSnapshot(issuedAt: issued))
        let rows = try await harness.stateRows(RoomEvents.room)

        // Assert
        #expect(outcome.keptStreamKeys == 1)
        #expect(rows.contains("m.room.topic| -> $streamTopic valid streamDelta"))
        #expect(rows.contains("org.example.fresh| -> $fresh valid streamDelta"))
        #expect(rows.contains("m.room.name| -> $chunkName valid snapshot"))
        #expect(!rows.contains { $0.hasPrefix("org.example.custom|") })
    }

    /// A complete snapshot applied in parts deletes, in its final part, exactly the non-member keys that no
    /// part wrote; the member list is partial between the parts (DC 6.4 step 5a, 6.6).
    @Test func statePartsDeleteOnlyKeysNoPartWrote() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(try RoomEvents.baseRoom())))
        let nonMember = try RoomEvents.baseRoom().filter { !["$alice", "$me", "$custom", "$topic"].contains($0.eventIdText) }
        let parts = [
            RoomStatePart(room: RoomEvents.room, membership: .join, index: 0, events: .roomState(nonMember), othersReceipts: []),
            RoomStatePart(
                room: RoomEvents.room, membership: .join, index: 1,
                events: .roomState([try RoomEvents.state("m.room.member", "@alice:example.org", #"{"membership":"join"}"#, id: "$alice2")]),
                othersReceipts: []),
        ]
        let scope = SnapshotScope.complete(types: StateTypeSelection(types: .all, members: .complete))
        let final = try RoomEvents.join(
            .after(
                StateBlock(events: [try RoomEvents.state("m.room.member", "@me:example.org", #"{"membership":"join"}"#, id: "$me2")]),
                scope: scope))

        // Act
        try await harness.apply(parts[0], scope: scope)
        let between = try await harness.meta(RoomEvents.room)
        try await harness.apply(parts[1], scope: scope)
        try await harness.apply(final)
        let rows = try await harness.stateRows(RoomEvents.room)

        // Assert
        guard case .known(let meta) = between, case .stale(.applyingParts, _) = meta.stateCoverage else {
            Issue.record("expected stale(applyingParts) between the parts, got \(between)")
            return
        }
        #expect(meta.memberCoverage == .partial(.partialData))
        #expect(
            rows == [
                "m.room.create| -> $create valid snapshot", "m.room.history_visibility| -> $visibility valid snapshot",
                "m.room.join_rules| -> $rules valid snapshot", "m.room.member|@alice:example.org -> $alice2 valid snapshot",
                "m.room.member|@me:example.org -> $me2 valid snapshot", "m.room.name| -> $name valid snapshot",
                "m.room.power_levels| -> $power valid snapshot",
            ])
    }

    /// A malformed state event whose key still reads takes the key as absent; one whose key does not read, or
    /// that names another room, is skipped and counted; the room's other events are applied (backbone 8.2, C47).
    @Test func malformedStateEventsAreIsolatedPerItem() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        let room = RoomEvents.room
        let delta = try RoomEvents.join(
            RoomEvents.fullSnapshot(
                try RoomEvents.baseRoom() + [
                    try RoomEvents.decode(
                        #"{"event_id":"$broken","type":"m.room.topic","state_key":"","sender":"@alice:example.org","origin_server_ts":1,"content":"not an object"}"#
                    ),
                    try RoomEvents.decode(#"{"event_id":"$nokey","type":"m.room.name","sender":"@alice:example.org","content":{"name":"x"}}"#),
                    try RoomEvents.decode(
                        #"{"event_id":"$foreign","room_id":"!other:example.org","type":"m.room.name","state_key":"","sender":"@alice:example.org","origin_server_ts":1,"content":{"name":"x"}}"#
                    ),
                ]))
        let facts = harness.facts

        // Act
        let outcome = try await harness.apply(delta)
        let rows = try await harness.stateRows(room)
        let topic = try await harness.read { txn throws(StoreFailure) in try facts.state("m.room.topic", of: room, in: txn) }

        // Assert
        #expect(outcome.skipped == [.envelopeUnreadable, .foreignRoom])
        #expect(rows.contains("m.room.topic| -> $broken invalidTreatedAbsent snapshot"))
        #expect(rows.contains("m.room.name| -> $name valid snapshot"))
        #expect(topic.isConfirmedAbsent)
    }

    /// Power levels written before the room version is known are validated with version 1's lenient rules;
    /// when the create event names version 11, they are validated again and string values read as absent
    /// (DC 6.6, rooms report M9).
    @Test func powerLevelsAreValidatedAgainWhenTheCreateEventNamesTheVersion() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        let early = try RoomEvents.join(
            RoomEvents.after([try RoomEvents.state("m.room.power_levels", "", #"{"users":{"@alice:example.org":"50"}}"#, id: "$stringPower")]))
        let create = try RoomEvents.join(
            .after(
                StateBlock(events: [try RoomEvents.state("m.room.create", "", #"{"room_version":"11"}"#, id: "$create")]),
                scope: .complete(types: StateTypeSelection(types: .listed([try EventType("m.room.create")]), members: .lazy))))

        // Act
        try await harness.apply(early)
        let before = try await harness.stateRows(RoomEvents.room)
        try await harness.apply(create)
        let after = try await harness.stateRows(RoomEvents.room)

        // Assert
        #expect(before == ["m.room.power_levels| -> $stringPower valid streamDelta"])
        #expect(after == ["m.room.create| -> $create valid snapshot", "m.room.power_levels| -> $stringPower invalidTreatedAbsent streamDelta"])
    }

    /// An event ID first received in one room is not applied to another room's state (DC 3.1, 6.4).
    @Test func eventOfAnotherRoomIsNotAppliedToState() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        let other = try RoomId("!other:example.org")
        try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(try RoomEvents.baseRoom(in: other)), in: other))
        let reused = try RoomEvents.join(RoomEvents.after([try RoomEvents.state("m.room.topic", "", #"{"topic":"Reused"}"#, id: "$topic")]))

        // Act
        let outcome = try await harness.apply(reused)
        let rows = try await harness.stateRows(RoomEvents.room)

        // Assert
        #expect(outcome.skipped == [.eventOfAnotherRoom])
        #expect(rows.isEmpty)
    }
}

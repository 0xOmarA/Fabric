import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import Testing

/// DC 8.1's inputs of the relations index: the events that entered their room's timeline. A state event that
/// only a state block carried has no relation row, thread assignment or effective content until a timeline
/// writer stores it, in `apply` and in the rebuild alike.
struct RelationsInputTests {
    /// A room joined with a complete state snapshot, then given a message with its edit and a back-paginated
    /// page holding one of the snapshot's state events: the snapshot's other events have no effective content,
    /// the paginated one has, the edit applies, and the audit finds no mismatch in any projection, the relations
    /// index included.
    @Test func stateSnapshotThenTimelineLeavesTheAuditNoMismatch() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let room = RoomID.make("snapshotThenTimeline")
        try await fixture.join(room, state: try SummaryState.room(room, members: [TestMember("@bob:example.org", "join", name: "Bob")]))
        let powerLevels = TestEvent(
            "snapshotThenTimeline_m.room.power_levels_", type: "m.room.power_levels", sender: SummaryFixture.alice, stateKey: "",
            content: ["users": ["@alice:example.org": 100]])

        // Act
        try await fixture.deliver(
            [.message("snapshot-message", "hello"), .edit("snapshot-edit", of: "snapshot-message", "hello again", timestamp: 2_000)], in: room)
        try await fixture.deliver([powerLevels], in: room, origin: .pagination)
        let effective = try await fixture.read { snapshot throws(StoreFailure) in
            try ["snapshotThenTimeline_m.room.create_", "snapshotThenTimeline_m.room.power_levels_", "snapshot-message"].map {
                name throws(StoreFailure) in try RelationsRead.effectiveContent(of: EventID.make(name), in: snapshot)
            }
        }
        let audit = try await fixture.audit([room])

        // Assert
        #expect(effective.count == 3)
        #expect(effective.first == .notComputed)
        #expect(effective.dropFirst().first?.editCount == 0)
        #expect(effective.last?.edit == .edited(by: EventID.make("snapshot-edit")))
        #expect(audit.isEmpty, "\(audit)")
    }
}

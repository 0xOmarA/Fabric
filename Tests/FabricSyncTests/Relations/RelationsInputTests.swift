import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// DC 8.1's inputs of the relations index: the events that entered their room's timeline. A state event that
/// only a state block carried has no relation row, thread assignment or effective content until a timeline
/// writer stores it, in `apply` and in the rebuild alike.
@Suite(.scratchDirectory)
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

    /// A state event a complete snapshot stored (`StateEventInsert`, not yet entered), then carried by a
    /// back-paginated page that the production timeline merge stores (`TimelineSlots.store`, whose
    /// `EventRowInsert` upgrades the row to entered): before the page it has no effective content or thread
    /// assignment, after it has both, the snapshot event no page carried still has neither, and the audit finds
    /// no mismatch. Without the upgrade the page leaves the event out of the relations index.
    @Test func stateBlockEventThenPaginatedPageEntersTheRelationsIndex() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let room = RoomID.make("stateThenPage")
        let powerLevels = try SummaryState.event("m.room.power_levels", "", #"{"users":{"@alice:example.org":100}}"#, in: room)
        let message = try RoomEvents.decode(
            """
            {"event_id":"$stateThenPage-message","type":"m.room.message","sender":"@bob:example.org",\
            "origin_server_ts":1700000001000,"content":{"msgtype":"m.text","body":"hello"}}
            """, in: room)
        let paged = EventID.make("stateThenPage_m.room.power_levels_")
        let unpaged = EventID.make("stateThenPage_m.room.create_")
        try await fixture.join(room, state: try SummaryState.room(room))
        let gap = try await fixture.syncLimited([message], in: room, prevBatch: "t-before-message")

        // Act
        let before = try await fixture.read { snapshot throws(StoreFailure) in try RelationsInputRead(paged, in: snapshot) }
        try await fixture.paginate([powerLevels], into: gap, in: room)
        let after = try await fixture.read { snapshot throws(StoreFailure) in
            try [paged, unpaged].map { id throws(StoreFailure) in try RelationsInputRead(id, in: snapshot) }
        }
        let audit = try await fixture.audit([room])

        // Assert
        #expect(before == RelationsInputRead(effective: .notComputed, assignment: .notComputed))
        #expect(after.count == 2)
        #expect(after.first?.effective.edit == .unedited)
        #expect(after.first?.effective.editCount == 0)
        #expect(after.first?.assignment == .main)
        #expect(after.last == RelationsInputRead(effective: .notComputed, assignment: .notComputed))
        #expect(audit.isEmpty, "\(audit)")
    }
}

/// What the relations index holds for one event: its effective content and the timeline it belongs to.
private struct RelationsInputRead: Equatable {
    /// The effective content pointer.
    let effective: EffectiveContentRead
    /// The thread assignment.
    let assignment: ThreadAssignmentRead

    /// Both outputs as stored.
    init(effective: EffectiveContentRead, assignment: ThreadAssignmentRead) {
        self.effective = effective
        self.assignment = assignment
    }

    /// Reads both outputs of `event` on `snapshot`.
    init(_ event: EventId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) {
        effective = try RelationsRead.effectiveContent(of: event, in: snapshot)
        assignment = try RelationsRead.threadAssignment(of: event, in: snapshot)
    }
}

import FabricCore
import FabricNotify
import FabricTestDoubles
import FabricTestScratchTesting
import Testing

/// The poster over a backlog (PN 1.8.3; backbone 9.1, BB-A22): a pass reads the live rows without their payloads
/// and opens only the payloads of the rows it adds, so a backlog of pending rows costs one header per row, not one
/// unsealed and decoded request per row (about 70 MB of the agent's footprint at BB-A22's 30,000 rows).
@Suite(.serialized, .scratchDirectory)
struct ReconcilerBacklogTests {
    /// The other member.
    static let bob = try! UserId("@bob:example.org")
    /// Rooms of the backlog.
    static let rooms = 20
    /// Messages per room, within the ledger's per-room pending cap of 50.
    static let messagesPerRoom = 50

    /// 1,000 pending messages in 20 rooms: preparing and one pass add the first 64 in decision order and open exactly
    /// those 64 payloads, where reading every live row with its payload opened all 1,000 twice.
    @Test func passOverABacklogOpensOnlyThePayloadsOfItsAdds() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        for index in 0..<Self.rooms {
            let room = try RoomId("!backlog\(index):example.org")
            try await fixture.createRoom(room, members: [Self.bob])
            try await fixture.sync(room, (0..<Self.messagesPerRoom).map { .text("$r\(index)m\($0)", from: Self.bob, "message \($0)") })
        }
        let pending = try await fixture.presented().filter { $0.row.state == .pending }
        let opened = fixture.readerKeys.readCount

        // Act
        try await fixture.reconciler.prepare()
        let outcome = try await fixture.reconciler.pass()
        let openedByPass = fixture.readerKeys.readCount - opened

        // Assert
        #expect(pending.count == Self.rooms * Self.messagesPerRoom)
        #expect(outcome.added.count == ReconcilerPlan.addLimit)
        #expect(outcome.added.map(\.identifier) == pending.sorted { $0.row.decisionSeq < $1.row.decisionSeq }.prefix(ReconcilerPlan.addLimit).map(\.row.identifier))
        #expect(outcome.next == .immediately)
        #expect(openedByPass == ReconcilerPlan.addLimit)
        await fixture.release()
    }

    /// The passes that follow drain the backlog 64 at a time: every pending row is added exactly once and the last
    /// pass leaves nothing pending.
    @Test func passesDrainTheBacklogAddingEveryRowOnce() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.reconciler.prepare()
        for index in 0..<4 {
            let room = try RoomId("!drain\(index):example.org")
            try await fixture.createRoom(room, members: [Self.bob])
            try await fixture.sync(room, (0..<Self.messagesPerRoom).map { .text("$d\(index)m\($0)", from: Self.bob, "message \($0)") })
        }
        var added: [NotificationIdentifier] = []
        var passes = 0

        // Act
        var next = NextPass.immediately
        while next == .immediately {
            let outcome = try await fixture.reconciler.pass()
            added += outcome.added.map(\.identifier)
            next = outcome.next
            passes += 1
        }
        let rows = try await fixture.presented()

        // Assert
        #expect(added.count == 4 * Self.messagesPerRoom)
        #expect(Set(added).count == added.count)
        #expect(passes == 4)
        #expect(rows.allSatisfy { $0.row.state == .delivered })
        #expect(try fixture.center.state().delivered.count == 4 * Self.messagesPerRoom)
        await fixture.release()
    }
}

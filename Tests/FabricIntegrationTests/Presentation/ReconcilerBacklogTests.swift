import FabricCore
import FabricNotify
import FabricTestDoubles
import FabricTestScratchTesting
import Testing

/// The reconciler works through a large backlog of pending notifications in bounded passes (PN 1.8.3; backbone 9.1,
/// BB-A22), as exact counts: each pass adds at most `ReconcilerPlan.addLimit` (64) of them, every notification is added
/// exactly once, and the rows a pass holds while it reads `L` (`notify.liveScanRows`) peak at one page of 256 whether
/// the backlog is 300 or 900 rows. It replaces the 24,000-event footprint run whose growth bound depended on the
/// allocator; the per-pass page bound over delivered rows is `ReconcilerScanCensusTests`'.
@Suite(.scratchDirectory, .scenarioAudit)
struct ReconcilerBacklogTests {
    /// The other member.
    static let bob = try! UserId("@bob:example.org")
    /// Three direct rooms the backlog is spread over.
    static let rooms = try! ["!a:example.org", "!b:example.org", "!c:example.org"].map(RoomId.init)
    /// The scan's meter.
    static let rows = CensusName("notify.liveScanRows")

    /// A backlog of 300 or 900 first presents, a third in each room, decided before the reconciler prepares: the passes
    /// add 64 at a time and the rest in the last (5 and 15 passes), the center receives each notification once and
    /// lists all of them, and the scan held one page of rows at most and none afterwards.
    @Test(arguments: [300, 900])
    func backlogIsAddedOnceEachInPassesOfSixtyFourHoldingOnePageOfRows(backlog: Int) async throws {
        // Arrange
        let census = ResourceCensus.standalone()
        let fixture = try await PosterFixture.make(census: census)
        for room in Self.rooms {
            try await fixture.createRoom(room, members: [Self.bob])
        }
        for (index, room) in Self.rooms.enumerated() {
            let share = backlog / Self.rooms.count
            for batch in stride(from: 0, to: share, by: 50) {
                try await fixture.sync(room, (batch..<min(batch + 50, share)).map { .text("$r\(index)m\($0)", from: Self.bob, "message \($0)") })
            }
        }
        try await fixture.reconciler.prepare()

        // Act
        var added: [Int] = []
        while true {
            let outcome = try await fixture.reconciler.pass()
            added.append(outcome.added.count)
            guard outcome.next == .immediately else {
                break
            }
        }
        let center = try fixture.center.state()

        // Assert
        let full = backlog / ReconcilerPlan.addLimit
        #expect(added == Array(repeating: ReconcilerPlan.addLimit, count: full) + [backlog - full * ReconcilerPlan.addLimit])
        #expect(center.adds.count == backlog)
        #expect(Set(center.adds.map(\.request.identifier)).count == backlog)
        #expect(center.delivered.count == backlog)
        #expect(census.heldBytes(Self.rows).reading == HeldReading(current: 0, peak: 256, imbalances: 0))
        await fixture.release()
    }
}

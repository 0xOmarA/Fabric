import FabricCore
import FabricNotify
import FabricTestDoubles
import FabricTestScratchTesting
import Testing

/// The reconciler works through a large backlog of pending notifications in bounded passes (PN 1.8.3; backbone 9.1,
/// BB-A22), as exact counts: each pass adds at most `ReconcilerPlan.addLimit` (64) of them, every notification is added
/// exactly once, and the rows a pass holds while it reads `L` (`notify.liveScanRows`) peak at one page of 256 whether
/// the backlog is 300 or 600 rows. It replaces the 24,000-event footprint run whose growth bound depended on the
/// allocator; the per-pass page bound over delivered rows is `ReconcilerScanCensusTests`'. The backlog is decided in
/// one sync, so the test's time goes to the passes it checks.
@Suite(.scratchDirectory, .scenarioAudit)
struct ReconcilerBacklogTests {
    /// The other member.
    static let bob = try! UserId("@bob:example.org")
    /// The direct room of the backlog.
    static let room = try! RoomId("!dm:example.org")
    /// The scan's meter.
    static let rows = CensusName("notify.liveScanRows")

    /// A backlog of 300 or 600 first presents decided before the reconciler prepares: the passes add 64 at a time and
    /// the rest in the last (5 and 10 passes), the center receives each notification once and lists all of them, and
    /// the scan held one page of rows at most and none afterwards.
    @Test(arguments: [300, 600])
    func backlogIsAddedOnceEachInPassesOfSixtyFourHoldingOnePageOfRows(backlog: Int) async throws {
        // Arrange
        let census = ResourceCensus.standalone()
        let fixture = try await PosterFixture.make(census: census)
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.sync(Self.room, (0..<backlog).map { .text("$b\($0)", from: Self.bob, "message \($0)") })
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

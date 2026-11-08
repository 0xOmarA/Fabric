import FabricCore
import FabricNotify
import FabricTestDoubles
import FabricTestScratchTesting
import Testing

/// The reconciler's scan meter (PN 1.8.3 step 2; backbone 6.4, CR-W13-70): a pass reads `L` a page of 256 row headers
/// at a time and a new owner's `prepare` reads the pending rows the same way, so the rows held at once, metered in
/// `notify.liveScanRows` of the reconciler's census, peak at one page whatever `L` holds and are back at zero once
/// the read returned. Two sizes of more than one page each show that the peak does not follow the row count.
@Suite(.scratchDirectory, .scenarioAudit)
struct ReconcilerScanCensusTests {
    /// The other member.
    static let bob = try! UserId("@bob:example.org")
    /// A direct room.
    static let room = try! RoomId("!dm:example.org")
    /// The scan's meter.
    static let rows = CensusName("notify.liveScanRows")
    /// The rows of one page (`PresentedSnapshot.pageSize`).
    static let page = 256

    /// With 300 or 600 notifications delivered and nothing pending, a pass reads every live row, holding at most one
    /// page of them at once, and holds none after it.
    @Test(arguments: [300, 600])
    func passOverDeliveredRowsHoldsOnePageOfThemAtOnce(delivered: Int) async throws {
        // Arrange
        let census = ResourceCensus.standalone()
        let fixture = try await PosterFixture.make(census: census)
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await Self.decide(delivered, in: fixture)
        while try await fixture.reconciler.pass().next == .immediately {}
        census.heldBytes(Self.rows).resetPeak()

        // Act
        let outcome = try await fixture.reconciler.pass()

        // Assert
        #expect(try fixture.center.state().delivered.count == delivered)
        #expect(outcome.added.isEmpty)
        #expect(census.heldBytes(Self.rows).reading == HeldReading(current: 0, peak: Self.page, imbalances: 0))
        await fixture.release()
    }

    /// With 300 or 600 first presents pending when the reconciler prepares, it reads them as its inherited set,
    /// holding at most one page of them at once, and holds none after it.
    @Test(arguments: [300, 600])
    func prepareOverPendingRowsHoldsOnePageOfThemAtOnce(pending: Int) async throws {
        // Arrange
        let census = ResourceCensus.standalone()
        let fixture = try await PosterFixture.make(census: census)
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await Self.decide(pending, in: fixture)

        // Act
        try await fixture.reconciler.prepare()

        // Assert
        #expect(try fixture.center.state().delivered.isEmpty)
        #expect(census.heldBytes(Self.rows).reading == HeldReading(current: 0, peak: Self.page, imbalances: 0))
        await fixture.release()
    }

    /// Syncs `count` messages from Bob, 50 per batch, each a first present the ledger decides.
    private static func decide(_ count: Int, in fixture: PosterFixture) async throws {
        for batch in stride(from: 0, to: count, by: 50) {
            try await fixture.sync(room, (batch..<min(batch + 50, count)).map { .text("$m\($0)", from: bob, "message \($0)") })
        }
    }
}

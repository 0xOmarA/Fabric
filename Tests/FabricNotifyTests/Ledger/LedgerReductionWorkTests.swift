import FabricCore
import FabricNotify
import FabricStore
import FabricTestScratchTesting
import FabricTestStore
import Testing

/// The reductions of a segment that marks every room, as counted work (PN 1.7.4 step 5; backbone 9.1; BB-A22;
/// docs/TESTING.md rule 4): a response whose device-list or receipt changes touch every room reduces every room's
/// open candidates in one transaction, so that transaction must cost each candidate a bounded read, never the
/// account's other rooms or every stored event again.
@Suite(.scratchDirectory)
struct LedgerReductionWorkTests {
    /// Rooms of 20 shown live candidates, 4 and then 40 of them, each reduced by one segment marking every room and
    /// moving the user's receipt over 10 messages of the first room: the segment's projection steps grow at most
    /// linearly with the rooms (within one step per room of the larger account, for the B-tree levels its tables
    /// gain), and in the larger account exactly those 10 candidates are withdrawn while the other 790 stay shown.
    @Test func segmentMarkingEveryRoomReducesCandidatesInStepsLinearInTheRooms() async throws {
        // Arrange
        var prepared: [Int: PreparedLedger] = [:]
        for rooms in [4, 40] {
            let fixture = try await LedgerFixture.make()
            prepared[rooms] = PreparedLedger(fixture: fixture, rooms: try await ReductionWorkload.prepare(fixture, rooms: rooms))
        }

        // Act
        let verdict = try await WorkScaling.expectAtMostLinear(sizes: [4, 40], tolerance: 40) { rooms in
            let ledger = try #require(prepared[rooms])
            return try await ReductionWorkload.markEveryRoom(ledger.rooms, coveringInFirstRoom: 10, in: ledger.fixture)
        }
        let large = try #require(prepared[40])
        let outcome = try await ReductionWorkload.outcome(large.rooms, in: large.fixture)
        for ledger in prepared.values {
            await ledger.fixture.release()
        }

        // Assert
        #expect(verdict.violations == [], "\(verdict.samples)")
        #expect(outcome == ReductionOutcome(shown: 40 * ReductionWorkload.eventsPerRoom - 10, withdrawnByReceipt: 10))
    }
}

/// A ledger store with its prepared rooms.
private struct PreparedLedger {
    /// The store.
    let fixture: LedgerFixture
    /// Its rooms, the first one receiving the receipt.
    let rooms: [RoomId]
}

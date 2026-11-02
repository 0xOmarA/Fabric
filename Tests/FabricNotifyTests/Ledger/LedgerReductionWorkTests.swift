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
///
/// Two counts guard it. The projection steps grow at most linearly with the rooms, so no room's work reads another
/// room's rows. The open-candidate rows the ledger's per-room steps read (`LedgerMemory.candidateRowsRead`) are
/// exactly the marked rooms' open candidates, each read once by its reductions: the re-evaluation reads a room's
/// candidates only for a decryption or arrived context, which a trust or receipt mark is not. Reading every
/// candidate a second time is a constant factor that a linear bound cannot see (the regression e7aaa5b8 fixed, about
/// 180 ms in the wall-clock suite this replaces); the exact count doubles under it. Reading each candidate's stored
/// event once more, the other half of that regression, leaves both counts alone, so a third count guards it: the
/// statement runs of the projection pass, a fixed set per marked room (11 across the projections today), grow by at
/// most `statementsPerAddedRoom` per added room, which one statement per candidate (a room's 10 more) exceeds.
@Suite(.scratchDirectory)
struct LedgerReductionWorkTests {
    /// The statement runs the projection pass may add per marked room: the 11 of the projections' fixed per-room
    /// reads and writes with room to spare, fewer than the 21 a statement per candidate makes.
    static let statementsPerAddedRoom = 15

    /// One account of rooms of 10 shown live candidates is reduced by a segment marking every room while it holds 4
    /// rooms and again once it holds 40; each segment also moves the user's receipt in the first room over 4 more
    /// messages. The first segment reads the 40 open candidates once, the second the 396 still open (the first room's
    /// 4 withdrawn ones are closed), the segments' projection steps grow at most linearly with the rooms (within one
    /// step per room of the larger account, for the B-tree levels its tables gain), the 36 added rooms add at most 15
    /// statement runs each to the projection pass, and at the end exactly the 8 covered candidates are withdrawn while
    /// the other 392 stay shown.
    @Test func segmentMarkingEveryRoomReadsEachOpenCandidateOnceInStepsLinearInTheRooms() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        let small = try await ReductionWorkload.prepare(fixture, rooms: 0..<4)
        var work: [Int: ReductionWork] = [:]

        // Act
        work[4] = try await ReductionWorkload.markEveryRoom(small, coveringInFirstRoom: 4, in: fixture)
        let large = try await small + ReductionWorkload.prepare(fixture, rooms: 4..<40)
        work[40] = try await ReductionWorkload.markEveryRoom(large, coveringInFirstRoom: 8, in: fixture)
        let verdict = try await WorkScaling.expectAtMostLinear(sizes: [4, 40], tolerance: 40) { rooms in
            try #require(work[rooms]).projectionSteps
        }
        let addedStatements = try #require(work[40]).projectionStatements - (try #require(work[4]).projectionStatements)
        let outcome = try await ReductionWorkload.outcome(large, in: fixture)
        await fixture.release()

        // Assert
        #expect(work[4]?.candidateRowsRead == Int64(4 * ReductionWorkload.eventsPerRoom))
        #expect(work[40]?.candidateRowsRead == Int64(40 * ReductionWorkload.eventsPerRoom - 4))
        #expect(verdict.violations == [], "\(verdict.samples)")
        #expect(addedStatements <= Int64(36 * Self.statementsPerAddedRoom), "\(work)")
        #expect(outcome == ReductionOutcome(shown: 40 * ReductionWorkload.eventsPerRoom - 8, withdrawnByReceipt: 8))
    }
}

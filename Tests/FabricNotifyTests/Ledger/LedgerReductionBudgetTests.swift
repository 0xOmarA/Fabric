import FabricTestScratchTesting
import Testing

/// The reductions of a segment that marks every room (PN 1.7.4 step 5; backbone 9.1; BB-A22): a response whose
/// device-list or receipt changes touch all 1,500 rooms reduces their 30,000 open candidates in one transaction, which
/// must leave room in the 200 ms segment budget for the rest of the segment. A wall-clock budget of a release build,
/// so a Budget suite run by `scripts/test.sh bench`.
@Suite(.serialized, .scratchDirectory)
struct LedgerReductionBudgetTests {
    /// 1,500 rooms of 20 shown live candidates, then one segment marking every room and moving the user's receipt
    /// over 10 messages of the first room: those 10 are withdrawn, the other 29,990 stay shown, and the projections of
    /// the segment take under 130 ms (about 90 ms measured), where reading every candidate twice and its stored event
    /// once took about 180 ms. The fastest of three such segments counts, since scheduling only adds time.
    @Test(.timeLimit(.minutes(10)))
    func segmentMarkingEveryRoomReducesThirtyThousandCandidatesWithinBudget() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        let rooms = try await ReductionWorkload.prepare(fixture)

        // Act
        var durations: [Duration] = []
        for _ in 0..<3 {
            durations.append(try await ReductionWorkload.markEveryRoom(rooms, coveringInFirstRoom: 10, in: fixture))
        }
        let outcome = try await ReductionWorkload.outcome(rooms, in: fixture)
        await fixture.release()

        // Assert
        #expect(outcome == ReductionOutcome(shown: rooms.count * ReductionWorkload.eventsPerRoom - 10, withdrawnByReceipt: 10))
        #expect(durations.min().map { $0 < .milliseconds(130) } == true, "projection times: \(durations)")
    }
}

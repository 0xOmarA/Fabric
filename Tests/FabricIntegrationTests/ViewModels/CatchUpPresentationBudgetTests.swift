import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// BB-A8's wall-clock clause (ES-B16: "no main-thread interval over 50 ms"), in the bench suite because it is a
/// release budget (`scripts/test.sh bench`); the per-frame counts of the same scenario are asserted in
/// `CatchUpPresentationTests`.
@Suite(.serialized, .scratchDirectory)
struct CatchUpPresentationBudgetTests {
    /// While the catch-up of 300 rooms commits and the room list applies it at 60 Hz, the main actor never stays
    /// unavailable for more than 50 ms, and the list ends showing every room's missed message.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(10)))
    func catchUpKeepsEveryMainActorIntervalUnderFiftyMilliseconds() async throws {
        try await RuntimeScenario.with(time: .system) { scenario in
            // Arrange
            let budget = Duration.milliseconds(50)

            // Act
            let run = try await CatchUpScenario.run(scenario)

            // Assert
            #expect(run.longestMainActorStall < budget, "\(run.longestMainActorStall)")
            #expect(run.previews.count == CatchUpScenario.roomCount)
            #expect(run.previews.allSatisfy { room, preview in run.expected[room].map { preview == .text(UserText($0)) } ?? false })
        }
    }
}

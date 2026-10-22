import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// BB-A8 (C20, C76; ES-B16): a catch-up of 300 rooms updated while Fabric was offline reaches a room-list view model
/// as at most one application per frame, against tuwunel with nio as the sender.
@Suite(.serialized, .scratchDirectory)
struct CatchUpPresentationTests {
    /// While the reconnecting owner applies the catch-up of 300 rooms, no frame applies more than once, the view model
    /// drains only the commits it listens to and applies at most once per drained record (records arriving between
    /// frames coalesce into one read), and at the end every room shows the message nio sent while Fabric was offline.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(10)))
    func catchUpProducesOneUIApplicationPerFrame() async throws {
        try await RuntimeScenario.with(time: .system) { scenario in
            // Arrange
            let count = CatchUpScenario.roomCount

            // Act
            let run = try await CatchUpScenario.run(scenario)

            // Assert
            #expect(run.applicationsPerFrame.allSatisfy { $0 <= 1 })
            #expect(run.applications == run.applicationsPerFrame.reduce(0, +))
            #expect(run.applications >= 1)
            #expect(run.reads >= run.applications)
            #expect(run.catchUpCommits >= 1)
            #expect(run.recordsDrained <= run.catchUpCommits)
            #expect(run.applications <= run.recordsDrained)
            #expect(run.previews.count == count)
            #expect(run.expected.count == count)
            #expect(run.previews.allSatisfy { room, preview in run.expected[room].map { preview == .text(UserText($0)) } ?? false })
        }
    }
}

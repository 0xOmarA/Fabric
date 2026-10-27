import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// `FabricHost`'s control loop (PN 4.4): every control line runs in its own child task, and a line that has been
/// answered must leave nothing behind in the host. A loop that keeps each ended child until it is awaited grows the
/// host's live heap by about 2.9 KB for each of the soak's lines, which PN-S28c's two-hour soak, at about nine lines a minute, read as
/// time-driven growth (BB CR-W13-14). The host's `footprint` line answers its live malloc heap (`heapInUse`), which
/// follows what the host still references where the physical footprint hides growth in the allocator's free space.
@Suite(.serialized, .scratchDirectory)
struct HostControlLoopSystemTests {
    /// The cheap control lines the measured run sends, each answered before the next is sent.
    static let measuredLines = 4_000

    /// An agent host answers 4,000 `status` lines one after another with its live heap at most 1 MiB above where it
    /// was after a warm-up of 200: under 263 bytes a line, a tenth of the 2.9 KB a kept child of a soak line costs, so a loop that
    /// keeps every ended child (19.7 MB here, about 4.9 KB a `status` line) fails, and the discarding group's run
    /// (13 KB smaller after than before) passes with the allocator's noise far inside the bound. The heap before is
    /// that of a running Swift process (1.3 to 2.3 MB), so an answer that reads no heap cannot pass.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(5)))
    func answeredControlLinesLeaveNoHeapBehind() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            for _ in 0..<200 {
                try await agent.command("status")
            }
            let before = try await agent.footprintReading()

            // Act
            for _ in 0..<Self.measuredLines {
                try await agent.command("status")
            }
            let after = try await agent.footprintReading()

            // Assert
            let growth = after.heapInUse - before.heapInUse
            #expect(before.heapInUse > 256 * 1_024, "a running host's live heap: \(before)")
            #expect(growth <= 1_024 * 1_024, "heap in use grew by \(growth) B over \(Self.measuredLines) lines: before \(before), after \(after)")
        }
    }
}

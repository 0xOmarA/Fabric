import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The poster's working set over a large backlog (PN 1.8.3; backbone 9.1; BB-A22): a pass reads `L` a page at a time
/// against the delivered list it read first and keeps decisions, not a header per live row, and the sightings key
/// each pending first present by its numbers. Measured in an exit-test child, because the other suites of the target
/// share this process; serialized so only one child runs at a time. The child's workload is one scenario, audited
/// (BB-A9, `ScenarioAudit`) before its scratch folder goes, since a suite trait does not reach an exit-test child.
@Suite(.serialized, .scratchDirectory)
struct ReconcilerFootprintTests {
    /// 24,000 first presents in 60 rooms are posted by back-to-back passes of 64 adds over a shared center's journal
    /// file, every pass comparing all of them with a delivered list that grows to 24,000: every notification is
    /// delivered once, and the passes raise the child's footprint high-water mark by less than 16 MB (about 12 MB
    /// measured, a third of it the journal fold of 24,000 delivered notifications the test presenter keeps), where
    /// reading every live row's header with its identifier string, sorting them in SQLite, and rebuilding the
    /// sightings and the delivered set on every pass raised it by about 26 MB. Weaker oracle: the kernel's lifetime
    /// maximum of the child's `phys_footprint`, which the child reads in-process (`BacklogPeak`).
    @Test(.timeLimit(.minutes(20)))
    func passesOverALargeBacklogKeepDecisionsNotRows() async throws {
        // Arrange
        let marker = BacklogWorkload.reportMarker

        // Act
        let result = await #expect(processExitsWith: .success, observing: [\.standardOutputContent]) {
            let report = try await withScratchDirectory(named: "backlog") { folder in
                try await ScenarioAudit.scope { try await BacklogWorkload.run(folder: folder) }
            }
            print(BacklogWorkload.reportMarker + String(decoding: try JSONEncoder().encode(report), as: UTF8.self))
        }
        let output = String(decoding: result?.standardOutputContent ?? [], as: UTF8.self)
        let line = try #require(output.split(separator: "\n").first { $0.hasPrefix(marker) })
        let report = try JSONDecoder().decode(BacklogFootprintReport.self, from: Data(line.dropFirst(marker.count).utf8))

        // Assert
        #expect(report.delivered == BacklogWorkload.rooms * BacklogWorkload.eventsPerRoom)
        #expect(report.added == report.delivered)
        #expect(report.passes >= report.delivered / 64)
        #expect(report.growth < 16_000_000, "footprint high-water mark rose by \(report.growth) bytes")
    }
}

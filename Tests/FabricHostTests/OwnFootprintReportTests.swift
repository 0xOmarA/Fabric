@testable import FabricHostKit
import FabricTestScratchTesting
import Testing

/// `OwnFootprint.read()`, the host's real footprint reading behind its `footprint` control line, read once in this
/// process. A report suite (docs/TESTING.md rules 3 and 4): the figures go into the release report and never fail
/// the run. The fold behind the reading is proved on literal figures by `FootprintHighWaterTests`; what no scripted
/// figure can show is that `read()` folds into the process-wide mark the `footprint` line answers, so that check
/// stays here, functionally, beside the figures.
@Suite(.reportRun)
struct OwnFootprintReportTests {
    /// One real reading answers a nonzero footprint and a maximum not below it, and the process's mark remembers at
    /// least the maximum it answered, so `read()` folds into `OwnFootprint.highWater` and not a mark of its own.
    /// Other tests of this process may read too, which only raises the mark, so the remembered maximum is bounded
    /// below rather than matched.
    @Test func processMarkKeepsTheMaximumAReadingAnswered() throws {
        // Arrange
        let mark = OwnFootprint.highWater

        // Act
        let reading = try OwnFootprint.read()
        let remembered = mark.fold(current: 0, kernelLifetimeMaximum: 0)
        try ReportRun.record(ReportFigure(scenario: "host.ownReading.current", unit: .bytes, samples: [Int64(clamping: reading.current)]))
        try ReportRun.record(
            ReportFigure(scenario: "host.ownReading.lifetimeMaximum", unit: .bytes, samples: [Int64(clamping: reading.lifetimeMaximum)]))

        // Assert
        #expect(reading.current > 0, "reading: \(reading)")
        #expect(reading.lifetimeMaximum >= reading.current, "reading: \(reading)")
        #expect(remembered.lifetimeMaximum >= reading.lifetimeMaximum, "reading: \(reading), remembered: \(remembered)")
    }

    /// `OwnHeap.bytesInUse()`, the `footprint` line's `heapInUse`, counts live allocations: while the test holds a
    /// 64 MiB block from the Swift allocator, the bytes in use are at least its size, whatever else the process frees
    /// meanwhile. A reading of nothing (zeros instead of libmalloc's figures) fails.
    @Test func heapInUseCountsABlockTheProcessHolds() throws {
        // Arrange
        let held = [UInt8](repeating: 1, count: 64 << 20)

        // Act
        let inUse = withExtendedLifetime(held) { OwnHeap.bytesInUse() }
        try ReportRun.record(ReportFigure(scenario: "host.ownHeap.inUseWhileHolding64MiB", unit: .bytes, samples: [Int64(inUse)]))

        // Assert
        #expect(inUse >= held.count, "in use: \(inUse)")
    }
}

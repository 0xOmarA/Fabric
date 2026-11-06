import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// `ProcessFootprint`, the in-process footprint reading of the report suites, read for real around a peak the
/// process gives back: the lifetime maximum is the kernel's high-water mark of the reading process, so memory touched
/// and given back between two readings still shows in the second while the current footprint has dropped.
///
/// A report suite (docs/TESTING.md rules 3 and 4): the figures go into the release report and never fail the run.
/// The fold and the plausibility check behind every reading are proved on literal figures by
/// `ProcessFootprintHighWaterTests`; what no scripted figure can show is that `read()` takes the kernel's
/// lifetime-maximum field, so this reading stays, as a report. Measured in an exit-test child, because the other
/// suites of the target share this process and move its footprint; the child prints its figures and the parent
/// records them, so the `REPORT` lines reach the run's log.
@Suite(.reportRun, .serialized)
struct ProcessFootprintReportTests {
    /// The size of the mapping the child touches and unmaps.
    static let touched = 128 << 20
    /// The prefix of the line the child prints its figures on.
    static let figuresMarker = "process-footprint-figures="

    /// A child writes 128 MiB of anonymous pages and unmaps them; the report holds its high-water mark before the
    /// mapping, after the release, and its current footprint after the release, in bytes. The run fails only on
    /// what the child must do functionally: it exits with success, which it does only when every reading passed the
    /// plausibility check and the process's mark remembers exactly the maximum its last reading answered (so
    /// `read()` folds into `ProcessFootprint.highWater` and not a mark of its own), its figures line arrives, and
    /// the mapping was written. No figure is compared with a bound.
    @Test func lifetimeMaximumReportOfAFreedPeak() async throws {
        // Arrange
        let marker = Self.figuresMarker

        // Act
        let result = await #expect(processExitsWith: .success, observing: [\.standardOutputContent]) {
            let before = try ProcessFootprint.read().lifetimeMaximum
            let sample = try TransientPages.touchAndRelease(bytes: Self.touched)
            let peak = try ProcessFootprint.read().lifetimeMaximum
            let after = try ProcessFootprint.read()
            let remembered = ProcessFootprint.highWater.fold(current: 0, kernelLifetimeMaximum: 0).lifetimeMaximum
            guard remembered == after.lifetimeMaximum else {
                throw PeakChildFailure.markLostTheAnsweredMaximum(answered: after.lifetimeMaximum, remembered: remembered)
            }
            let figures = PeakFigures(before: before, peak: peak, current: after.current, sample: sample)
            print(Self.figuresMarker + String(decoding: try JSONEncoder().encode(figures), as: UTF8.self))
        }
        let output = String(decoding: result?.standardOutputContent ?? [], as: UTF8.self)
        let line = try #require(output.split(separator: "\n").first { $0.hasPrefix(marker) })
        let figures = try JSONDecoder().decode(PeakFigures.self, from: Data(line.dropFirst(marker.count).utf8))
        try ReportRun.record(ReportFigure(scenario: "harness.freedPeak.maximumBefore", unit: .bytes, samples: [Int64(clamping: figures.before)]))
        try ReportRun.record(ReportFigure(scenario: "harness.freedPeak.maximumAfter", unit: .bytes, samples: [Int64(clamping: figures.peak)]))
        try ReportRun.record(ReportFigure(scenario: "harness.freedPeak.currentAfter", unit: .bytes, samples: [Int64(clamping: figures.current)]))

        // Assert
        #expect(figures.sample == 1)
    }
}

/// What the child read around the mapping.
private struct PeakFigures: Codable {
    /// The high-water mark before the mapping.
    let before: UInt64
    /// The high-water mark after it was unmapped.
    let peak: UInt64
    /// The current footprint after it was unmapped.
    let current: UInt64
    /// A byte of the mapping.
    let sample: UInt8
}

/// Why the child gave up before printing its figures, which makes it exit with failure.
private enum PeakChildFailure: Error {
    /// The process's mark, read by folding nothing into it, held another maximum than the last reading answered:
    /// `read()` folded into a mark other than `ProcessFootprint.highWater`.
    case markLostTheAnsweredMaximum(answered: UInt64, remembered: UInt64)
}

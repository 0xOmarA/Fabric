import FabricTestHarness
import Foundation
import Testing

/// `ProcessFootprint`, the in-process footprint reading of the footprint budgets, and `BacklogPeak`, the high-water
/// mark those budgets compare (BB-A22's backlog, the scaled key import): the lifetime maximum is the kernel's
/// high-water mark of the reading process, so memory touched and given back between two readings still shows in the
/// second while the current footprint has dropped. Measured in an exit-test child, because the other suites of the
/// target share this process and move its footprint.
@Suite(.serialized)
struct ProcessFootprintTests {
    /// The size of the mapping the child touches and unmaps.
    static let touched = 128 << 20
    /// The prefix of the report line the child prints.
    static let reportMarker = "process-footprint-report="

    /// A child that writes 128 MiB of anonymous pages and unmaps them raises its high-water mark by at least that
    /// much, while its current footprint afterwards lies at least half of it below the mark; a reading that inspected
    /// another process, or returned the current footprint as the peak, misses the short peak a pass made and gave back.
    @Test(.timeLimit(.minutes(2))) func lifetimeMaximumKeepsAPeakThatWasFreedAgain() async throws {
        // Arrange
        let marker = Self.reportMarker

        // Act
        let result = await #expect(processExitsWith: .success, observing: [\.standardOutputContent]) {
            let probe = BacklogPeak()
            let before = try probe.peak()
            let sample = try TransientPages.touchAndRelease(bytes: Self.touched)
            let peak = try probe.peak()
            let current = try ProcessFootprint.read().current
            let report = FootprintPeakReport(before: before, peak: peak, current: current, sample: sample)
            print(Self.reportMarker + String(decoding: try JSONEncoder().encode(report), as: UTF8.self))
        }
        let output = String(decoding: result?.standardOutputContent ?? [], as: UTF8.self)
        let line = try #require(output.split(separator: "\n").first { $0.hasPrefix(marker) })
        let report = try JSONDecoder().decode(FootprintPeakReport.self, from: Data(line.dropFirst(marker.count).utf8))

        // Assert
        #expect(report.sample == 1)
        #expect(report.peak >= report.before + UInt64(Self.touched), "the peak rose by \(report.peak - min(report.peak, report.before)) bytes")
        #expect(report.peak >= report.current + UInt64(Self.touched / 2), "the footprint after the release lies \(report.peak - min(report.peak, report.current)) bytes below the peak")
    }
}

/// What the child read around the mapping.
private struct FootprintPeakReport: Codable {
    /// The high-water mark before the mapping.
    let before: UInt64
    /// The high-water mark after it was unmapped.
    let peak: UInt64
    /// The current footprint after it was unmapped.
    let current: UInt64
    /// A byte of the mapping.
    let sample: UInt8
}

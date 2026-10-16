import FabricTestHarness
import Foundation
import Testing

/// `ProcessFootprint`, the in-process footprint reading of the footprint budgets (`BacklogPeak`): its lifetime
/// maximum is the kernel's high-water mark of the reading process, so memory touched and freed again between two
/// readings still shows in the second. Measured in an exit-test child, because the other suites of the target share
/// this process and move its footprint.
@Suite(.serialized)
struct ProcessFootprintTests {
    /// The size of the buffer the child touches and frees.
    static let touched = 128 << 20
    /// The prefix of the report line the child prints.
    static let reportMarker = "process-footprint-report="

    /// A child that fills 128 MiB and frees it raises its lifetime maximum by at least that much, while its
    /// current footprint after the free stays at or below the maximum; a reading that inspected another process or
    /// returned the current footprint as the peak would miss the freed buffer.
    @Test(.timeLimit(.minutes(2))) func lifetimeMaximumKeepsAPeakThatWasFreedAgain() async throws {
        // Arrange
        let marker = Self.reportMarker

        // Act
        let result = await #expect(processExitsWith: .success, observing: [\.standardOutputContent]) {
            let before = try ProcessFootprint.read()
            let sample = Self.touchAndFree(bytes: Self.touched)
            let after = try ProcessFootprint.read()
            let report = FootprintPeakReport(before: before.lifetimeMaximum, peak: after.lifetimeMaximum, current: after.current, sample: sample)
            print(Self.reportMarker + String(decoding: try JSONEncoder().encode(report), as: UTF8.self))
        }
        let output = String(decoding: result?.standardOutputContent ?? [], as: UTF8.self)
        let line = try #require(output.split(separator: "\n").first { $0.hasPrefix(marker) })
        let report = try JSONDecoder().decode(FootprintPeakReport.self, from: Data(line.dropFirst(marker.count).utf8))

        // Assert
        #expect(report.sample == 1)
        #expect(report.peak >= report.before + UInt64(Self.touched), "the peak rose by \(report.peak - min(report.peak, report.before)) bytes")
        #expect(report.current <= report.peak)
    }

    /// Fills a buffer of `bytes` (every page written) and frees it, returning one of its bytes so the buffer cannot
    /// be optimised away.
    private static func touchAndFree(bytes: Int) -> UInt8 {
        let buffer = [UInt8](repeating: 1, count: bytes)
        return buffer[bytes / 2]
    }
}

/// What the child read around the buffer.
private struct FootprintPeakReport: Codable {
    /// The lifetime maximum before the buffer.
    let before: UInt64
    /// The lifetime maximum after it was freed.
    let peak: UInt64
    /// The current footprint after it was freed.
    let current: UInt64
    /// A byte of the buffer.
    let sample: UInt8
}

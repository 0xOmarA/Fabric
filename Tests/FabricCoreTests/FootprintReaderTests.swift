import FabricCore
import Testing

/// Literal samples only. Real process measurements belong to the report suites.
struct FootprintReaderTests {
    /// Job 1022-003137-e255 saw the kernel maximum lag the current reading by one 16 KiB page.
    /// The next sample must keep that peak until the kernel reports a higher one.
    @Test func currentAndKernelPeaksBothSurviveLaterSamples() throws {
        // Arrange
        let meter = FootprintReader()

        // Act
        let first = try meter.read { .init(current: 9_995_032, lifetimeMaximum: 9_978_648) }
        let lower = try meter.read { .init(current: 8_000_000, lifetimeMaximum: 9_990_000) }
        let peak = try meter.read { .init(current: 7_000_000, lifetimeMaximum: 12_000_000) }
        let last = try meter.read { .init(current: 0, lifetimeMaximum: 0) }

        // Assert
        #expect(first == .init(current: 9_995_032, lifetimeMaximum: 9_995_032))
        #expect(lower == .init(current: 8_000_000, lifetimeMaximum: 9_995_032))
        #expect(peak == .init(current: 7_000_000, lifetimeMaximum: 12_000_000))
        #expect(last == .init(current: 0, lifetimeMaximum: 12_000_000))
        #expect(meter.highWater == 12_000_000)
    }

    /// A broken report sample cannot inflate a later maximum, even if its kernel peak was larger.
    @Test func zeroIsRejectedBeforeRecordingThePeakInReports() throws {
        // Arrange
        let meter = FootprintReader(rejectZero: true)

        // Act
        let refused = Result { try meter.read { .init(current: 0, lifetimeMaximum: 50_000_000) } }
        let later = try meter.read { .init(current: 6_000_000, lifetimeMaximum: 7_000_000) }

        // Assert
        #expect(throws: FootprintFailure.implausible(current: 0, lifetimeMaximum: 50_000_000)) { try refused.get() }
        #expect(later == .init(current: 6_000_000, lifetimeMaximum: 7_000_000))
    }
}

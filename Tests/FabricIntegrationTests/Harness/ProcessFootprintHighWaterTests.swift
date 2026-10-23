import FabricTestHarness
import Testing

/// `ProcessFootprintHighWater`, the fold behind `ProcessFootprint.read()` (PN 4.4, BB CR-W13-6): the kernel moves
/// `ri_lifetime_max_phys_footprint` after the footprint it tracks, so one reading can answer a current footprint
/// above the lifetime maximum, and the maximum a footprint budget answers must still be at least every footprint a
/// reading saw.
struct ProcessFootprintHighWaterTests {
    /// The figures of the failing sweep (job 1022-003137-e255): one `proc_pid_rusage` call answered a current
    /// footprint one 16 KiB page above its lifetime maximum; the folded reading answers the current figure as the
    /// maximum and keeps the current figure as it was.
    @Test func aKernelMaximumAPageBelowTheCurrentFootprintIsRaisedToIt() {
        // Arrange
        let mark = ProcessFootprintHighWater()

        // Act
        let reading = mark.fold(current: 9_995_032, kernelLifetimeMaximum: 9_978_648)

        // Assert
        #expect(reading.current == 9_995_032)
        #expect(reading.lifetimeMaximum == 9_995_032)
    }

    /// A kernel maximum above the current footprint is the high-water mark, so the fold answers it unchanged
    /// rather than the current figure.
    @Test func aKernelMaximumAboveTheCurrentFootprintIsAnsweredAsItIs() {
        // Arrange
        let mark = ProcessFootprintHighWater()

        // Act
        let reading = mark.fold(current: 5_000_000, kernelLifetimeMaximum: 7_000_000)

        // Assert
        #expect(reading.current == 5_000_000)
        #expect(reading.lifetimeMaximum == 7_000_000)
    }

    /// A footprint an earlier reading saw stays in the maximum when the kernel's mark never caught up with it and
    /// the footprint has fallen since, so the answered maximum never falls between two readings.
    @Test func aLaterReadingKeepsAFootprintAnEarlierReadingSaw() {
        // Arrange
        let mark = ProcessFootprintHighWater()
        _ = mark.fold(current: 10_000_000, kernelLifetimeMaximum: 9_000_000)

        // Act
        let later = mark.fold(current: 8_000_000, kernelLifetimeMaximum: 9_500_000)

        // Assert
        #expect(later.current == 8_000_000)
        #expect(later.lifetimeMaximum == 10_000_000)
    }

    /// `ProcessFootprint.read()` folds its reading into the process's mark, so the mark remembers at least the maximum the
    /// reading answered, which is never below the reading's own current footprint.
    @Test func readingTheProcessFootprintFoldsItIntoTheProcessMark() throws {
        // Arrange
        let mark = ProcessFootprint.highWater

        // Act
        let reading = try ProcessFootprint.read()
        let remembered = mark.fold(current: 0, kernelLifetimeMaximum: 0)

        // Assert
        #expect(reading.current > 0, "reading: \(reading)")
        #expect(reading.lifetimeMaximum >= reading.current, "reading: \(reading)")
        #expect(remembered.lifetimeMaximum >= reading.lifetimeMaximum, "reading: \(reading), remembered: \(remembered)")
    }
}

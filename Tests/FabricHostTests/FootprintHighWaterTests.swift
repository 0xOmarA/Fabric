@testable import FabricHostKit
import Testing

/// `FootprintHighWater`, the fold behind `OwnFootprint.read()` (PN 4.4, BB CR-W13-6): the kernel moves
/// `ri_lifetime_max_phys_footprint` after the footprint it tracks, so one reading can answer a current footprint
/// above the lifetime maximum, and the maximum the host's `footprint` line answers must still be at least every
/// footprint a reading saw.
struct FootprintHighWaterTests {
    /// The figures of the failing sweep (job 1022-003137-e255): one `proc_pid_rusage` call answered a current
    /// footprint one 16 KiB page above its lifetime maximum; the folded reading answers the current figure as the
    /// maximum and keeps the current figure as it was.
    @Test func aKernelMaximumAPageBelowTheCurrentFootprintIsRaisedToIt() {
        // Arrange
        let mark = FootprintHighWater()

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
        let mark = FootprintHighWater()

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
        let mark = FootprintHighWater()
        _ = mark.fold(current: 10_000_000, kernelLifetimeMaximum: 9_000_000)

        // Act
        let later = mark.fold(current: 8_000_000, kernelLifetimeMaximum: 9_500_000)

        // Assert
        #expect(later.current == 8_000_000)
        #expect(later.lifetimeMaximum == 10_000_000)
    }

    /// `fold(kernel:)`, the seam `OwnFootprint.read()` passes its `proc_pid_rusage` call to, answers the kernel's
    /// figures folded into the mark it is called on, and the mark keeps the maximum afterwards: a later fold of
    /// nothing still answers it. A fresh mark, so the process-wide mark the host's `footprint` line answers never
    /// sees literal figures (docs/TESTING.md rule 3).
    @Test func aReadingFoldsTheKernelFiguresIntoTheGivenMark() throws {
        // Arrange
        let mark = FootprintHighWater()

        // Act
        let reading = try mark.fold(kernel: { .init(current: 5_000_000, lifetimeMaximum: 7_000_000) })
        let remembered = mark.fold(current: 0, kernelLifetimeMaximum: 0)

        // Assert
        #expect(reading.current == 5_000_000)
        #expect(reading.lifetimeMaximum == 7_000_000)
        #expect(remembered.lifetimeMaximum == 7_000_000)
    }
}

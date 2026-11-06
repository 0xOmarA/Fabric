import FabricTestHarness
import Testing

/// `ProcessFootprintHighWater`, the fold behind `ProcessFootprint.read()` (PN 4.4, BB CR-W13-6): the kernel moves
/// `ri_lifetime_max_phys_footprint` after the footprint it tracks, so one reading can answer a current footprint
/// above the lifetime maximum, and the maximum a footprint report answers must still be at least every footprint a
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

    /// `fold(kernel:)`, the seam `ProcessFootprint.read()` passes its `proc_pid_rusage` call to, folds each kernel
    /// reading into the mark it is called on: a footprint the first reading saw stays the maximum of the second,
    /// whose kernel maximum lags it, and the second's current figure is answered as the kernel gave it. Literal
    /// figures into a fresh mark, so no real reading gates (docs/TESTING.md rule 3).
    @Test func kernelFiguresAreFoldedIntoTheGivenMark() throws {
        // Arrange
        let mark = ProcessFootprintHighWater()
        _ = try mark.fold(kernel: { .init(current: 10_000_000, lifetimeMaximum: 9_000_000) })

        // Act
        let later = try mark.fold(kernel: { .init(current: 8_000_000, lifetimeMaximum: 9_500_000) })

        // Assert
        #expect(later.current == 8_000_000)
        #expect(later.lifetimeMaximum == 10_000_000)
    }

    /// `fold(kernel:)` refuses a kernel reading whose current figure is zero, which no running process answers, so
    /// a broken reading never passes for a small one; the refused reading's lifetime maximum stays out of the mark,
    /// so a later reading below it answers its own maximum. The kernel closure never throws, so the refusal can only
    /// be the plausibility check's.
    @Test func aZeroCurrentFigureIsRefusedAndLeavesTheMarkWhereItWas() throws {
        // Arrange
        let mark = ProcessFootprintHighWater()

        // Act
        let refused = Result { try mark.fold(kernel: { .init(current: 0, lifetimeMaximum: 50_000_000) }) }
        let later = try mark.fold(kernel: { .init(current: 6_000_000, lifetimeMaximum: 7_000_000) })

        // Assert
        #expect(throws: (any Error).self) { try refused.get() }
        #expect(later.current == 6_000_000)
        #expect(later.lifetimeMaximum == 7_000_000)
    }
}

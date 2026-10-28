import FabricTestScratchTesting
import FabricTestStore
import Testing

/// The differential work checks of `WorkScaling` (docs/TESTING.md rule 4): each bound holds exactly when the counts
/// meet it, a broken bound names the size that broke it, and a meaningless setup measures nothing.
struct WorkScalingTests {
    /// Counts that stay within the tolerance of the first size, above or below it, are independent of the size;
    /// every size is measured once, in the given order.
    @Test func countsWithinToleranceOfTheFirstSizeAreIndependent() async {
        // Arrange
        let counts: [Int: Int64] = [10: 50, 100: 52, 1_000: 48]
        let measured = MeasuredSizes()

        // Act
        let verdict = await WorkScaling.expectIndependent(sizes: [10, 100, 1_000], tolerance: 2) { size in
            measured.sizes.append(size)
            return counts[size, default: -1]
        }

        // Assert
        #expect(verdict.violations == [])
        #expect(verdict.bound == .independent)
        #expect(measured.sizes == [10, 100, 1_000])
        #expect(
            verdict.samples == [
                WorkSample(size: 10, work: 50), WorkSample(size: 100, work: 52), WorkSample(size: 1_000, work: 48),
            ])
    }

    /// A count one past the tolerance in either direction breaks independence, and each violation names its size,
    /// its count and the first size's count.
    @Test func countPastTheToleranceInEitherDirectionBreaksIndependence() async {
        // Arrange
        let counts: [Int: Int64] = [10: 50, 100: 47, 1_000: 53]

        // Act
        let verdict = await WorkScaling.expectIndependent(sizes: [10, 100, 1_000], tolerance: 2) { size in
            counts[size, default: -1]
        }

        // Assert
        #expect(
            verdict.violations == [
                .departsFromBase(size: 100, work: 47, base: 50, tolerance: 2),
                .departsFromBase(size: 1_000, work: 53, base: 50, tolerance: 2),
            ])
    }

    /// Work that grows with the size ratio, even a ratio that is not a whole number, is at most linear; one step
    /// more than the scaled count, or a quadratic count, is not.
    @Test func linearBoundAdmitsTheScaledCountAndNothingMore() async {
        // Arrange
        let linear: [Int: Int64] = [150: 300, 400: 800]
        let oneMore: [Int: Int64] = [150: 300, 400: 801]
        let quadratic: [Int: Int64] = [10: 100, 100: 10_000]

        // Act
        let linearVerdict = await WorkScaling.expectAtMostLinear(sizes: [150, 400], tolerance: 0) {
            linear[$0, default: -1]
        }
        let oneMoreVerdict = await WorkScaling.expectAtMostLinear(sizes: [150, 400], tolerance: 0) {
            oneMore[$0, default: -1]
        }
        let tolerated = await WorkScaling.expectAtMostLinear(sizes: [150, 400], tolerance: 1) {
            oneMore[$0, default: -1]
        }
        let quadraticVerdict = await WorkScaling.expectAtMostLinear(sizes: [10, 100], tolerance: 0) {
            quadratic[$0, default: -1]
        }

        // Assert
        #expect(linearVerdict.violations == [])
        #expect(
            oneMoreVerdict.violations == [
                .exceedsLinear(size: 400, work: 801, base: WorkSample(size: 150, work: 300), tolerance: 0)
            ])
        #expect(tolerated.violations == [])
        #expect(
            quadraticVerdict.violations == [
                .exceedsLinear(size: 100, work: 10_000, base: WorkSample(size: 10, work: 100), tolerance: 0)
            ])
    }

    /// A setup that cannot compare anything (one size, sizes that do not grow, a size that is not positive, a
    /// negative tolerance) fails with its reason and never runs the measured work.
    @Test func meaninglessSetupFailsWithoutMeasuring() async {
        // Arrange
        let measured = MeasuredSizes()

        // Act
        let single = await WorkScaling.expectIndependent(sizes: [100], tolerance: 0) { size in
            measured.sizes.append(size)
            return 1
        }
        let flat = await WorkScaling.expectAtMostLinear(sizes: [100, 100], tolerance: 0) { size in
            measured.sizes.append(size)
            return 1
        }
        let zero = await WorkScaling.expectAtMostLinear(sizes: [0, 10], tolerance: 0) { size in
            measured.sizes.append(size)
            return 1
        }
        let negative = await WorkScaling.expectIndependent(sizes: [10, 100], tolerance: -1) { size in
            measured.sizes.append(size)
            return 1
        }

        // Assert
        #expect(single.violations == [.tooFewSizes(count: 1)])
        #expect(flat.violations == [.sizesNotIncreasing(previous: 100, next: 100)])
        #expect(zero.violations == [.sizeNotPositive(size: 0)])
        #expect(negative.violations == [.negativeTolerance(-1)])
        #expect(measured.sizes == [])
    }

    /// A comparison whose scaled count does not fit in `Int64` is reported as a violation at that size instead of
    /// trapping or wrapping into a pass.
    @Test func comparisonPastInt64IsAViolationNotATrap() async {
        // Arrange
        let counts: [Int: Int64] = [1: .max, 2: .max]

        // Act
        let verdict = await WorkScaling.expectAtMostLinear(sizes: [1, 2], tolerance: 0) { counts[$0, default: -1] }

        // Assert
        #expect(verdict.violations == [.overflow(size: 2)])
    }
}

/// The sizes a measured closure was called with, in call order.
private final class MeasuredSizes {
    /// The sizes so far.
    var sizes: [Int] = []
}

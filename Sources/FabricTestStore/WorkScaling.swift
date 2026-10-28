/// The differential work checks of docs/TESTING.md rule 4: run one operation at several sizes of the thing that
/// must not matter (or must matter at most linearly) and compare the counted work, never a duration.
///
/// The helpers return a `WorkScalingVerdict` instead of recording an issue themselves, because this module is linked
/// into executables that cannot load Swift Testing; a test asserts on the verdict's violations, which name every
/// size that broke the bound:
///
/// ```swift
/// let verdict = await WorkScaling.expectIndependent(sizes: [200, 2_000], tolerance: 0) { rooms in
///     try await firstPageSteps(rooms: rooms)
/// }
/// #expect(verdict.violations == [])
/// ```
package enum WorkScaling {
    /// Measures `work` once at every size, in the given order, and checks that each count stays within `tolerance`
    /// of the count at the first size, in either direction: the work is independent of the size.
    ///
    /// Counted work is deterministic, so one measurement per size suffices; `tolerance` covers a fixed number of
    /// extra steps (for example one more B-tree level), never noise.
    package static func expectIndependent<Failure: Error>(
        sizes: [Int], tolerance: Int64, work: (Int) async throws(Failure) -> Int64
    ) async throws(Failure) -> WorkScalingVerdict {
        try await sampleAndJudge(sizes: sizes, tolerance: tolerance, bound: .independent, work: work)
    }

    /// Measures `work` once at every size, in the given order, and checks that each count is at most the count at
    /// the first size scaled by the size ratio, plus `tolerance`: `work(s) * s0 <= work(s0) * s + tolerance * s0`,
    /// so the work grows at most linearly with the size and a quadratic term fails.
    package static func expectAtMostLinear<Failure: Error>(
        sizes: [Int], tolerance: Int64, work: (Int) async throws(Failure) -> Int64
    ) async throws(Failure) -> WorkScalingVerdict {
        try await sampleAndJudge(sizes: sizes, tolerance: tolerance, bound: .atMostLinear, work: work)
    }

    /// Validates the sizes and the tolerance, measures every size and judges each against the first.
    private static func sampleAndJudge<Failure: Error>(
        sizes: [Int], tolerance: Int64, bound: WorkScalingBound, work: (Int) async throws(Failure) -> Int64
    ) async throws(Failure) -> WorkScalingVerdict {
        let setupViolations = setupViolations(sizes: sizes, tolerance: tolerance)
        guard setupViolations.isEmpty else {
            return WorkScalingVerdict(bound: bound, samples: [], violations: setupViolations)
        }
        var samples: [WorkSample] = []
        for size in sizes {
            samples.append(WorkSample(size: size, work: try await work(size)))
        }
        guard let base = samples.first else {
            return WorkScalingVerdict(bound: bound, samples: samples, violations: [.tooFewSizes(count: 0)])
        }
        let violations = samples.dropFirst().compactMap { sample in
            judge(sample, against: base, bound: bound, tolerance: tolerance)
        }
        return WorkScalingVerdict(bound: bound, samples: samples, violations: violations)
    }

    /// What is wrong with the setup itself: fewer than two sizes, a size that is not positive, sizes that do not
    /// grow, or a negative tolerance. Any of these makes the comparison meaningless, so nothing is measured.
    private static func setupViolations(sizes: [Int], tolerance: Int64) -> [WorkScalingViolation] {
        var violations: [WorkScalingViolation] = []
        if sizes.count < 2 {
            violations.append(.tooFewSizes(count: sizes.count))
        }
        violations += sizes.filter { $0 <= 0 }.map { .sizeNotPositive(size: $0) }
        violations += zip(sizes, sizes.dropFirst()).filter { $0.0 >= $0.1 }.map {
            .sizesNotIncreasing(previous: $0.0, next: $0.1)
        }
        if tolerance < 0 {
            violations.append(.negativeTolerance(tolerance))
        }
        return violations
    }

    /// The violation of `sample` against `base`, if any. The linear bound is compared by cross-multiplication so
    /// a non-integer size ratio stays exact; a product too large for `Int64` is a violation of its own rather
    /// than a trap.
    private static func judge(
        _ sample: WorkSample, against base: WorkSample, bound: WorkScalingBound, tolerance: Int64
    ) -> WorkScalingViolation? {
        switch bound {
        case .independent:
            let (difference, overflow) = sample.work.subtractingReportingOverflow(base.work)
            guard !overflow else {
                return .overflow(size: sample.size)
            }
            return difference.magnitude > tolerance.magnitude
                ? .departsFromBase(size: sample.size, work: sample.work, base: base.work, tolerance: tolerance) : nil
        case .atMostLinear:
            let baseSize = Int64(base.size)
            let size = Int64(sample.size)
            let (scaledWork, workOverflow) = sample.work.multipliedReportingOverflow(by: baseSize)
            let (scaledBase, baseOverflow) = base.work.multipliedReportingOverflow(by: size)
            let (scaledTolerance, toleranceOverflow) = tolerance.multipliedReportingOverflow(by: baseSize)
            let (limit, limitOverflow) = scaledBase.addingReportingOverflow(scaledTolerance)
            guard !workOverflow, !baseOverflow, !toleranceOverflow, !limitOverflow else {
                return .overflow(size: sample.size)
            }
            return scaledWork > limit
                ? .exceedsLinear(size: sample.size, work: sample.work, base: base, tolerance: tolerance) : nil
        }
    }
}

/// Which bound a `WorkScaling` check applied.
package enum WorkScalingBound: Sendable, Hashable {
    /// Every count within the tolerance of the first.
    case independent
    /// Every count at most the first scaled by the size ratio, plus the tolerance.
    case atMostLinear
}

/// One measurement: the work counted at one size.
package struct WorkSample: Sendable, Hashable {
    /// The size the operation ran at.
    package let size: Int
    /// The work it counted.
    package let work: Int64

    /// The work counted at `size`.
    package init(size: Int, work: Int64) {
        self.size = size
        self.work = work
    }
}

/// Why a `WorkScaling` check failed.
package enum WorkScalingViolation: Sendable, Hashable {
    /// Fewer than two sizes: nothing to compare.
    case tooFewSizes(count: Int)
    /// A size of zero or less, which no ratio can scale.
    case sizeNotPositive(size: Int)
    /// Two neighbouring sizes that do not grow.
    case sizesNotIncreasing(previous: Int, next: Int)
    /// A negative tolerance, which no count could meet.
    case negativeTolerance(Int64)
    /// The work at `size` differs from the first size's `base` by more than `tolerance`.
    case departsFromBase(size: Int, work: Int64, base: Int64, tolerance: Int64)
    /// The work at `size` exceeds the first sample scaled linearly, plus `tolerance`.
    case exceedsLinear(size: Int, work: Int64, base: WorkSample, tolerance: Int64)
    /// The comparison at `size` does not fit in `Int64`.
    case overflow(size: Int)
}

/// The outcome of a `WorkScaling` check: every sample it took and every bound it found broken.
///
/// Not discardable on purpose: a test that ignores the verdict checks nothing.
package struct WorkScalingVerdict: Sendable, Hashable, CustomStringConvertible {
    /// The bound that was checked.
    package let bound: WorkScalingBound
    /// The measurements, in size order; empty when the setup was invalid.
    package let samples: [WorkSample]
    /// The broken bounds; empty when the work scaled as required.
    package let violations: [WorkScalingViolation]

    /// The samples and violations, for the message of a failed expectation.
    package var description: String {
        let measured = samples.map { "\($0.size): \($0.work)" }.joined(separator: ", ")
        return "\(bound) over [\(measured)]: \(violations.isEmpty ? "holds" : "\(violations)")"
    }
}

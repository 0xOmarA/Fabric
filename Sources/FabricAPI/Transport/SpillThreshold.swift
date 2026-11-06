/// The size above which a `/sync` body leaves memory for its spill file (backbone 2.1, DC 6.3 step 3, 6.5): the
/// stream's `staging/spill/sync.json`, which the coordinator writes, and a bootstrap chunk's `bootstrap.json`, which
/// the bootstrap job writes.
///
/// Production always uses `standard`. A test lowers it, as it lowers `SegmentBudget`, so that a body of a few
/// kilobytes takes the spill path a body of megabytes takes in production, without the test building megabytes of
/// server state. Only positive sizes exist, so no threshold makes every body spill before its first byte.
///
/// ```swift
/// let threshold = SpillThreshold.standard          // 4 MiB
/// let lowered = try SpillThreshold(bytes: 4_096)   // a test's
/// ```
package struct SpillThreshold: Sendable, Hashable {
    /// The most bytes a body may hold in memory; a body larger than this spills.
    package let bytes: Int

    /// The production threshold: 4 MiB.
    package static let standard = SpillThreshold(validated: 4 * 1_024 * 1_024)

    /// A threshold of `bytes`, which must be positive.
    package init(bytes: Int) throws(SpillThresholdError) {
        guard bytes > 0 else {
            throw .notPositive
        }
        self.init(validated: bytes)
    }

    /// A threshold whose size is known to be positive.
    private init(validated bytes: Int) {
        self.bytes = bytes
    }

    /// Whether a body of `count` bytes spills.
    package func exceeded(by count: Int) -> Bool {
        count > bytes
    }
}

/// Why a spill threshold could not be made.
package enum SpillThresholdError: Error, Sendable, Equatable {
    /// The size was zero or negative.
    case notPositive
}

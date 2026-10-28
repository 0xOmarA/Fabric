package import FabricTestDoubles
package import FabricTestScratch
package import Foundation

/// Why a scenario failed to prepare or run.
package enum BenchFailure: Error, Sendable, Equatable {
    /// `prepare` could not build what the scenario measures.
    case preparation(BenchFailureCause)
    /// A run could not complete, so its duration would mean nothing.
    case iteration(BenchFailureCause)
}

/// What went wrong in a scenario, matchable by callers and tests.
package enum BenchFailureCause: Error, Sendable, Equatable {
    /// The scenario's scratch folder could not be created.
    case workspaceUnavailable(URL, SystemFailure)
    /// The scratch facility gave the scenario no folder (or `freshFolder` ran before `create`).
    case scratchUnavailable(ScratchFailure)
    /// Seeding a store failed.
    case seeding(SyntheticSeedingError)
    /// The synthetic sync body came out empty.
    case emptySyncBody
    /// An operation produced a different number of items than the scenario's fixed input implies.
    case unexpectedCount(expected: Int, actual: Int)
    /// The measurement ended with no recorded runs.
    case noMeasuredRuns
    /// The input `prepare` builds (an encoded image) could not be made, or a run found none.
    case inputUnavailable
}

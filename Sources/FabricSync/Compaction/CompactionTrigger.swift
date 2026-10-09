internal import FabricStore

/// When the compaction job starts a run (DC 5.5 table, DC 16): commit counts and the store budget, never time.
///
/// The decision reads only the store: the commit counter, the job's record, the store's live size and whether a
/// forgotten room waits for deletion. No clock is an input, so an idle store (no commits) never starts a run however
/// long it sits, and an idle agent is never woken for one (backbone 9.1 agent idle rule); the drain asks only when a
/// commit or a safety pass woke it anyway.
///
/// ```swift
/// switch CompactionTrigger.decide(inputs, policy: policy) {
/// case .start(let reasons): ...
/// case .notDue: ...
/// }
/// ```
package enum CompactionTrigger {
    /// Whether a run is due, and why.
    package static func decide(_ inputs: CompactionTriggerInputs, policy: CompactionPolicy) -> CompactionDecision {
        var reasons: Set<CompactionReason> = []
        if inputs.forgottenRoomsWaiting {
            reasons.insert(.forgottenRooms)
        }
        if inputs.commit &- inputs.record.lastRunCommit >= policy.periodCommits {
            reasons.insert(.commits)
        }
        if inputs.live > inputs.budget {
            switch inputs.record.budget {
            case .withinBudget:
                reasons.insert(.overBudget)
            case .overBudget(let reached, _) where inputs.live.hasGrownPastRetriggerSize(of: reached):
                reasons.insert(.overBudget)
            case .overBudget:
                break
            }
        }
        return reasons.isEmpty ? .notDue : .start(reasons)
    }
}

/// What the trigger reads.
package struct CompactionTriggerInputs: Sendable, Equatable {
    /// `store_meta.commit_seq`.
    package let commit: Int64
    /// The job's record.
    package let record: CompactionRecord
    /// The store's live bytes.
    package let live: StoreBytes
    /// The budget in force.
    package let budget: StoreBytes
    /// Whether a forgotten room still has rows to delete.
    package let forgottenRoomsWaiting: Bool

    /// Inputs from their parts.
    package init(commit: Int64, record: CompactionRecord, live: StoreBytes, budget: StoreBytes, forgottenRoomsWaiting: Bool) {
        self.commit = commit
        self.record = record
        self.live = live
        self.budget = budget
        self.forgottenRoomsWaiting = forgottenRoomsWaiting
    }
}

/// The trigger's answer.
package enum CompactionDecision: Sendable, Equatable {
    /// Nothing is due.
    case notDue
    /// A run is due for these reasons.
    case start(Set<CompactionReason>)
}

/// Why a run started.
package enum CompactionReason: Sendable, Hashable {
    /// The periodic commit count passed (DC 5.5: every 20,000 commits).
    case commits
    /// The store exceeds its budget, and has grown 5% past the size a run that could not bring it under budget left.
    case overBudget
    /// A forgotten room waits for its rows to be deleted.
    case forgottenRooms
}

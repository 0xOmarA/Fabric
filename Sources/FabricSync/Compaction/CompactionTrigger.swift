internal import FabricStore

/// When the compaction job starts a run (DC 5.5 table, DC 16): commit counts and forgotten rooms, never time and never
/// the store's size (no message is removed because the store grew; owner 2026-11-23).
///
/// The decision reads only the store: the commit counter, the job's record and whether a forgotten room waits for
/// deletion. No clock is an input, so an idle store (no commits) never starts a run however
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
        return reasons.isEmpty ? .notDue : .start(reasons)
    }
}

/// What the trigger reads.
package struct CompactionTriggerInputs: Sendable, Equatable {
    /// `store_meta.commit_seq`.
    package let commit: Int64
    /// The job's record.
    package let record: CompactionRecord
    /// Whether a forgotten room still has rows to delete.
    package let forgottenRoomsWaiting: Bool

    /// Inputs from their parts.
    package init(commit: Int64, record: CompactionRecord, forgottenRoomsWaiting: Bool) {
        self.commit = commit
        self.record = record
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
    /// A forgotten room waits for its rows to be deleted.
    case forgottenRooms
}

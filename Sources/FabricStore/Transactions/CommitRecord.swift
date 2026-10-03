package import FabricCore

/// Ambient values a projection may read besides persisted data (backbone 2.3).
package struct CommitContext: Sendable, Equatable {
    /// What the app showed, with instants, read at BEGIN (`lastInput` refreshed from `InputIdleSource`);
    /// `.none` in the agent and the host's agent role.
    package let attention: AttentionFacts
    /// The writer's `ContinuousClock` reading at BEGIN; every recency predicate is evaluated against it.
    package let now: ContinuousClock.Instant
    /// When the response this transaction applies was received.
    package let receivedAt: ContinuousClock.Instant

    /// A context from its parts.
    package init(attention: AttentionFacts, now: ContinuousClock.Instant, receivedAt: ContinuousClock.Instant) {
        self.attention = attention
        self.now = now
        self.receivedAt = receivedAt
    }
}

/// A store version: generation and commit counter (backbone 2.3).
package struct StoreVersion: Sendable, Hashable, Comparable {
    /// The ownership generation at the time.
    package let generation: OwnershipGeneration
    /// The commit counter at the time.
    package let commitSeq: CommitSeq

    /// A version from its parts.
    package init(generation: OwnershipGeneration, commitSeq: CommitSeq) {
        self.generation = generation
        self.commitSeq = commitSeq
    }

    /// Orders by commit counter, which is monotonic across generations.
    package static func < (lhs: Self, rhs: Self) -> Bool { lhs.commitSeq < rhs.commitSeq }
}

/// A value with the store version it was read at.
package struct Versioned<Value: Sendable>: Sendable {
    /// The value.
    package let value: Value
    /// The version.
    package let version: StoreVersion

    /// A value read at `version`.
    package init(value: Value, version: StoreVersion) {
        self.value = value
        self.version = version
    }
}

/// A value together with the record of the commit that produced it.
package struct Committed<Value: Sendable>: Sendable {
    /// The body's result.
    package let value: Value
    /// The commit.
    package let record: CommitRecord

    /// A committed value.
    package init(value: Value, record: CommitRecord) {
        self.value = value
        self.record = record
    }
}

/// What one commit changed; the unit of the change feed.
package struct CommitRecord: Sendable, Equatable {
    /// Store-wide commit counter after this commit; monotonic across generations.
    package let commitSeq: CommitSeq
    /// The generation that wrote it.
    package let generation: OwnershipGeneration
    /// Why it ran.
    package let origin: CommitOrigin
    /// Every input and derived kind it changed, by scope.
    package let changes: DirtySet

    /// A record from its parts.
    package init(commitSeq: CommitSeq, generation: OwnershipGeneration, origin: CommitOrigin, changes: DirtySet) {
        self.commitSeq = commitSeq
        self.generation = generation
        self.origin = origin
        self.changes = changes
    }

    /// The version the store is at after this commit.
    package var version: StoreVersion {
        StoreVersion(generation: generation, commitSeq: commitSeq)
    }
}

/// What a statement does to derived values. Every write states it; there is no default (backbone 2.3).
package enum StatementEffect: Sendable, Equatable {
    /// The statement changes inputs of these kinds at these scopes.
    case changes([InputKind: Set<DirtyScope>])
    /// The statement writes only bookkeeping no projection reads (intent attempts, quarantine).
    case bookkeeping
}

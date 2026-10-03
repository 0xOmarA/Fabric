package import FabricCore
internal import FabricProtocol
internal import FabricStore

/// Where a room's state came from (DC 6.4, 6.5).
package enum StateDelivery: Sendable, Equatable {
    /// The acknowledging sync stream: drives the own-membership machine and writes every key.
    case stream(SyncBatchKind)
    /// A complete snapshot fetched outside the stream (a bootstrap chunk): never changes own membership, and
    /// keys the stream wrote after the request was issued keep the stream's value.
    case fetchedSnapshot(issuedAt: CommitSeq)
}

/// What a delivery implies for the key writes.
extension StateDelivery {
    /// Whether newer stream keys are protected.
    var protection: SnapshotProtection {
        switch self {
        case .stream: .none
        case .fetchedSnapshot(let issuedAt): .streamWins(issuedAt: issuedAt)
        }
    }

    /// The arrival recorded for new events.
    var arrival: StateEventArrival {
        switch self {
        case .stream(let kind): StateEventArrival(kind)
        case .fetchedSnapshot: .snapshot
        }
    }

    /// The evidence a valid `m.room.encryption`, or a snapshot without one, records.
    func evidence(for scope: SnapshotScope) -> EncryptionEvidence {
        switch (self, scope) {
        case (.stream(.skeleton), .complete): .initialSyncSnapshot
        case (.stream(.incremental), .complete), (.fetchedSnapshot, _): .fullStateSnapshot
        case (.stream, .delta): .streamStateEvent
        }
    }
}

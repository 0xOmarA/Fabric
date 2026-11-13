/// Which request of the acknowledging stream a sync response answers (backbone 2.3; set by the sync
/// engine, read by the notification ledger as classification evidence).
package enum SyncBatchKind: Sendable, Equatable {
    /// A request without `since`.
    case skeleton(SkeletonKind)
    /// A request carrying `since`, with what the engine observed since the previous response.
    case incremental(ObservationWindow)
}

/// Why a skeleton was requested.
package enum SkeletonKind: Sendable, Equatable {
    /// First sync of a new store: establishes notification horizons; nothing notifies.
    case initialLogin
    /// After a continuity loss on an existing store: new latest events notify by their evidence.
    case afterContinuityLoss
}

/// How long the events of a response can have waited at the homeserver before this process received
/// them. Measured on `ContinuousClock` (counts sleep): inside one `SyncEngine` instance, or from the
/// machine receipt stored with `since` (its boot session and the machine's continuous clock since boot,
/// one clock for every process until a reboot; DC 6.3 step 4, CR-W13-4). The window itself is never
/// persisted.
package enum ObservationWindow: Sendable, Equatable {
    /// `since` came from a response this engine instance received, or from one whose stored machine
    /// receipt is of this boot session; `span` is the time from that response's receipt to this
    /// response's receipt, an upper bound on every event's wait.
    case continuous(span: Duration)
    /// No receipt of the response that produced `since` bounds it: another boot session, a receipt
    /// that was never stamped, or one ahead of this response's: no bound.
    case unobserved
}

/// The identity of a sync request's starting point (backbone 2.3; set by the sync engine): SHA-256 of
/// the `since` it carried, or, for a skeleton, SHA-256 of the ASCII string "skeleton" followed by the
/// 8-byte big-endian continuity epoch the skeleton starts. A re-request from the same position after a
/// yield, kill or crash has the same digest, so the ledger continues the same catch-up episode
/// (PN 1.7.5); FabricSync computes it with FabricCrypto, this type validates and carries the 32 bytes.
package struct SyncPositionDigest: Sendable, Hashable {
    /// The 32 digest bytes.
    package let bytes: [UInt8]

    /// Validates 32 digest bytes.
    package init(bytes: [UInt8]) throws(CounterError) {
        guard bytes.count == 32 else {
            throw .wrongLength(bytes.count)
        }
        self.bytes = bytes
    }

    /// The input of a skeleton's digest: "skeleton" followed by the big-endian continuity epoch.
    package static func skeletonPreimage(continuityEpoch: Int64) -> [UInt8] {
        Array("skeleton".utf8) + (0..<8).reversed().map { UInt8(truncatingIfNeeded: continuityEpoch >> (8 * $0)) }
    }
}

/// Why a pagination page was fetched (backbone 2.3; set by DC's pagination controller). It supplies focus
/// context and gap-fill bookkeeping; it never decides whether an event can notify (PN 1.7.3), only, for a page the
/// user viewed or an unignore refetch, that an eligible one is not presented.
package enum PaginationPurpose: Sendable, Equatable {
    /// Older history the user scrolled towards (before the notification horizon, or in a visible gap).
    case visibleGap(RoomId)
    /// The notification gap fill of a gap recorded after the horizon (DC `sync.notificationGapFill`).
    case notificationGapFill
    /// Exact unread counts (app only).
    case unreadPrefetch
    /// Search coverage back-fill (app only).
    case searchBackfill
    /// A focused view around an event (`/context`, permalinks, server search results).
    case focus
    /// The events the server withheld from a room while the account ignored their sender, fetched after the unignore
    /// (DC `sync.unignoreRefetch`). PN presents none of them: they are old news by then.
    case unignoreRefetch(RoomId)
}

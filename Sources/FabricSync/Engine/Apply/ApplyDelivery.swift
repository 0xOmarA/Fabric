package import FabricCore
package import FabricE2EE
internal import FabricProtocol
package import FabricStore

/// Where the response a unit belongs to came from, and what its units therefore do (DC 6.4, 6.5).
///
/// The acknowledging stream drives own membership, applies the head, may quarantine a room, and advances the
/// position in its final unit. A bootstrap chunk is a snapshot fetched outside the stream: its head is ignored
/// (D1), its state keys lose to newer stream keys, its timeline merges by overlap only, and its rooms' plan rows
/// are marked done instead of a position moving.
package enum ApplyDelivery: Sendable {
    /// A response of the acknowledging stream.
    case stream(StreamResponse)
    /// A bootstrap chunk.
    case bootstrap(BootstrapResponse)
}

/// A stream response's identity (backbone 2.2, 2.3).
package struct StreamResponse: Sendable, Equatable {
    /// Which request it answers.
    package let kind: SyncBatchKind
    /// The position it was requested from, compared by every unit.
    package let planned: PlannedPosition
    /// `next_batch`, stored by the final unit.
    package let nextBatch: SyncToken
    /// The live filter's digest, stored with the position.
    package let filterDigest: [UInt8]
    /// The store's commit when the request was issued (EI R6).
    package let issuedAtCommit: CommitSeq
    /// The homeserver's `Date` of the response.
    package let serverTime: Knowledge<ServerInstant>
    /// The request's trace.
    package let trace: TraceID
    /// The response's machine receipt, stored with `nextBatch` (`MachineReceipt`, BB CR-W13-4).
    package let receipt: ReceiptStamp

    /// A stream response from its parts.
    package init(
        kind: SyncBatchKind, planned: PlannedPosition, nextBatch: SyncToken, filterDigest: [UInt8], issuedAtCommit: CommitSeq,
        serverTime: Knowledge<ServerInstant>, trace: TraceID, receipt: ReceiptStamp
    ) {
        self.kind = kind
        self.planned = planned
        self.nextBatch = nextBatch
        self.filterDigest = filterDigest
        self.issuedAtCommit = issuedAtCommit
        self.serverTime = serverTime
        self.trace = trace
        self.receipt = receipt
    }

    /// EI's view of the response.
    func ingestContext(toDeviceCount: Int) -> IngestContext {
        let continuity: SyncContinuity =
            switch planned {
            case .incremental(let since, _): .incremental(since: since)
            case .skeleton: .initial(previous: nil)
            }
        return IngestContext(
            continuity: continuity, nextBatch: nextBatch, issuedAtCommit: issuedAtCommit, serverTime: serverTime, toDeviceCount: toDeviceCount)
    }
}

/// A bootstrap chunk's identity (DC 6.5).
package struct BootstrapResponse: Sendable, Equatable {
    /// The store's commit when the chunk was requested: stream keys written after it win (C85, C49).
    package let issuedAt: CommitSeq
    /// The stream's continuity epoch when the chunk was requested.
    package let epoch: ContinuityEpoch
    /// The chunk's trace.
    package let trace: TraceID

    /// A chunk from its parts.
    package init(issuedAt: CommitSeq, epoch: ContinuityEpoch, trace: TraceID) {
        self.issuedAt = issuedAt
        self.epoch = epoch
        self.trace = trace
    }
}

/// What the units of one response have done so far, carried from unit to unit by the caller (the transaction body
/// is synchronous and cannot keep state of its own). It lives in memory only, so it holds nothing a later unit
/// needs after a kill between units: the member coverage a delta's state parts restore is kept in the store
/// (`PartsCoverageStore`), because a response requested again after a kill runs its first part again.
package struct ResponseLedger: Sendable, Equatable {
    /// Rooms whose state part failed: later parts are skipped and the final part is quarantined (DC 6.9).
    package var failedRooms: [RoomId: StoreFailure] = [:]
    /// Rooms whose final part or whole delta was applied or quarantined, in order.
    package var finishedRooms: [RoomId] = []
    /// Joined rooms a skeleton planned for bootstrap so far: their count is the next room's priority.
    package var plannedRooms = 0

    /// An empty ledger.
    package init() {}
}

/// What one unit did, for the engine's log and liveness.
package struct UnitOutcome: Sendable {
    /// The ledger after the unit.
    package let ledger: ResponseLedger
    /// Rooms quarantined by this unit.
    package let quarantined: [RoomId]
    /// What the to-device step did, when the unit carried head sections.
    package let toDevice: ToDeviceSummary?
    /// The malformed timeline items of the unit's applied rooms (a quarantined room's are in its quarantine row),
    /// which the caller reports once the unit committed (`MalformedTimelineItems.report(trace:to:log:)`, PN-S15).
    package let malformedTimeline: MalformedTimelineItems
}

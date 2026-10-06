internal import FabricCore
package import FabricStore
internal import FabricSync
package import FabricWork

/// Creates the intents the ledger decided in its transaction (change record CR-W7-1): the `sync.notificationGapFill`
/// of a gap-work row, with the row's own `intent_id` as the intent's ID (PN 1.7.7 rule 1), and DC's
/// `sync.refreshRoomState` for an undetermined push evaluation (PN 1.7.6).
///
/// The ledger is a projection and may not create intents itself: an intent's row marks `outgoing`, an input of
/// earlier stages (backbone 2.3). So the ledger writes the durable work row and a mark of this job in the same
/// transaction, and the job's chunk creates the intent in its own transaction. A crash in between leaves the mark,
/// so the intent is created at the next drain; a work row deleted in between (its gap closed) creates nothing.
/// `anyOwner`: the agent creates its gap fills too (attack R1-B1).
///
/// ```swift
/// try jobs.register(NotifyWorkJob(kinds: kinds))
/// ```
package struct NotifyWorkJob: DeferredJob {
    /// `notify.work`.
    package static let name = JobName("notify.work")
    /// Either role.
    package static let drainPolicy = DrainPolicy.anyOwner
    /// Level 2: the gap fill must start soon after its gap is placed.
    package static let priority = JobPriority.high

    /// The intent kinds the intents are created through.
    private let creator: IntentCreator

    /// A job creating intents through `kinds`.
    package init(kinds: IntentKindRegistry) {
        creator = IntentCreator(kinds: kinds)
    }

    /// The most urgent marks, at most 64 per chunk.
    package func prepareChunk(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JobChunkPlanning<[JobMark]> {
        let marks = try JobMarks.next(job: Self.name, limit: 64, in: snapshot)
        return marks.isEmpty ? .drained : .chunk(marks)
    }

    /// Nothing to compute.
    package func compute(_ plan: [JobMark]) async throws(JobFailure) -> [JobMark] {
        plan
    }

    /// Creates each marked intent whose work still exists, and removes the marks.
    package func commit(_ output: [JobMark], in txn: inout WriteTransaction) throws(StoreFailure) -> JobOutcome {
        for mark in output {
            switch NotifyWorkItem(mark.item) {
            case .gapFill(let intent):
                try createGapFill(intent, in: &txn)
            case .stateFetch(let room):
                if case .interned(let roomId) = try txn.identifier(of: room) {
                    _ = try RefreshRoomStateKind.enqueue(roomId, creator: creator, trace: .random(), in: &txn)
                }
            case .none:
                break
            }
            try JobMarks.remove(job: Self.name, item: mark.item, in: &txn)
        }
        return .progressed(processed: output.count)
    }

    /// Marks the creation of the gap fill of the work row `intent` (in the ledger's transaction).
    static func markGapFill(intent: IntentID, in txn: inout WriteTransaction) throws(StoreFailure) {
        try JobMarks.add(job: name, item: NotifyWorkItem.gapFill(intent).bytes, priority: MarkPriority(0), in: &txn)
    }

    /// Marks a state fetch of `room` (in the ledger's transaction).
    static func markStateFetch(room: RoomNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        try JobMarks.add(job: name, item: NotifyWorkItem.stateFetch(room).bytes, priority: MarkPriority(1), in: &txn)
    }

    /// Creates the gap fill of a work row with the row's own ID, when the row still exists.
    private func createGapFill(_ intent: IntentID, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard let row = try txn.query(GapWorkByIntentQuery.byIntent, intent.bytes).first, case .interned(let room) = try txn.identifier(of: row.room) else {
            return
        }
        let new = NewIntent<NotificationGapFillKind>(
            id: intent, payload: NotificationGapFillPayload(intent: intent, room: room),
            key: IdempotencyKey(kind: NotificationGapFillKind.id, naturalText: "notifygap:\(intent)"), source: .internalWork, dependencies: [],
            trace: .random())
        _ = try creator.insert(new, in: &txn)
    }
}

/// One mark of `NotifyWorkJob`: `g` and a work row's intent ID, or `s` and a room's integer.
enum NotifyWorkItem: Equatable {
    /// Create the gap fill of this work row.
    case gapFill(IntentID)
    /// Fetch this room's state.
    case stateFetch(RoomNid)

    /// The item of a stored mark, `nil` for bytes this build does not write.
    init?(_ bytes: [UInt8]) {
        guard let tag = bytes.first else {
            return nil
        }
        let body = Array(bytes.dropFirst())
        switch tag {
        case UInt8(ascii: "g"):
            guard let intent = try? IntentID(bytes: body) else {
                return nil
            }
            self = .gapFill(intent)
        case UInt8(ascii: "s"):
            guard body.count == 8, let room = try? RoomNid(body.reduce(Int64(0)) { ($0 << 8) | Int64($1) }) else {
                return nil
            }
            self = .stateFetch(room)
        default:
            return nil
        }
    }

    /// The stored bytes.
    var bytes: [UInt8] {
        switch self {
        case .gapFill(let intent): [UInt8(ascii: "g")] + intent.bytes
        case .stateFetch(let room): [UInt8(ascii: "s")] + (0..<8).reversed().map { UInt8(truncatingIfNeeded: room.value >> (8 * $0)) }
        }
    }
}

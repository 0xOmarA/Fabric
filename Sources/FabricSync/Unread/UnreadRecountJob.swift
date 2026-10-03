internal import FabricCore
package import FabricStore
package import FabricWork

/// Recounts the rooms a push-rule change flagged `rulesChanged` (DC 4.2, 5.5 `recount`; attack R1-P6).
///
/// The delivering transaction only flags the rooms with unread events and adds a `job_mark` per room; this
/// job drains the marks a few rooms per chunk, rebuilding each room with the current rules (which clears the
/// flag). Either owner may drain it, so the agent keeps counts right while the app is closed.
///
/// ```swift
/// try registry.register(UnreadRecountJob(counts: counts))
/// ```
package struct UnreadRecountJob: DeferredJob {
    /// `recount`.
    package static let name = JobName("recount")
    /// The app or the agent.
    package static let drainPolicy = DrainPolicy.anyOwner
    /// Level 2.
    package static let priority = JobPriority.high

    /// The projection whose rebuild recounts a room.
    private let counts: UnreadCounts

    /// Rooms rebuilt per chunk, well under the 50 ms chunk budget at the 1,000-event cap.
    private static let roomsPerChunk = 4

    /// A job over `counts`.
    package init(counts: UnreadCounts) {
        self.counts = counts
    }

    /// The mark item of a room: its integer, eight bytes big-endian.
    static func item(_ room: RoomNid) -> [UInt8] {
        (0..<8).reversed().map { UInt8(truncatingIfNeeded: room.value >> (Int64($0) * 8)) }
    }

    /// The next rooms to recount.
    package func prepareChunk(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JobChunkPlanning<[JobMark]> {
        let marks = try JobMarks.next(job: Self.name, limit: Self.roomsPerChunk, in: snapshot)
        return marks.isEmpty ? .drained : .chunk(marks)
    }

    /// Nothing to do off the transaction.
    package func compute(_ plan: [JobMark]) async throws(JobFailure) -> [JobMark] {
        plan
    }

    /// Rebuilds each marked room and removes its mark.
    package func commit(_ output: [JobMark], in txn: inout WriteTransaction) throws(StoreFailure) -> JobOutcome {
        for mark in output {
            let value = mark.item.reduce(Int64(0)) { ($0 << 8) | Int64($1) }
            if let nid = try? RoomNid(value), case .interned(let room) = try txn.identifier(of: nid) {
                try counts.rebuildRoom(room, in: &txn)
            }
            try JobMarks.remove(job: Self.name, item: mark.item, in: &txn)
        }
        return .progressed(processed: output.count)
    }
}

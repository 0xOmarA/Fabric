package import FabricCore
package import FabricRichText
package import FabricStore
package import FabricWork

/// Continues a latest-event scan that hit the incremental bound (DC 10.3, attack R1-P5): when the pointed
/// event stops qualifying and no candidate lies within 200 items before it, the summary shows no latest item
/// and leaves a `latestEventScan` mark naming the room and the last item read; this job reads further back in
/// chunks of `LatestEventLimits.fullScanChunk` items, each chunk one short transaction, until it finds a
/// candidate, reaches the start of the main sequence, or finds that the room has a latest item again.
///
/// A mark's item is the room's integer (eight big-endian bytes) followed by the stored bytes of the order key
/// to continue below, so a chunk that stops early replaces its mark with the next position and the scan
/// resumes there after a restart. Any owner may drain it (the agent's notification bodies read previews too).
///
/// ```swift
/// let jobs = try DeferredJobRegistry([LatestEventScanJob(ownUser: me, plaintext: payloads, previewWords: words), ...])
/// ```
package struct LatestEventScanJob: DeferredJob {
    /// The chunk's marks.
    package typealias Plan = [LatestScanMark]
    /// The same marks; the job has no off-transaction work.
    package typealias Output = [LatestScanMark]

    /// `latestEventScan`.
    package static let name = JobName("latestEventScan")
    /// Either role.
    package static let drainPolicy = DrainPolicy.anyOwner
    /// After recounts and gap prefetch, before compaction.
    package static let priority = JobPriority.normal
    /// Marks handled per chunk.
    static let marksPerChunk = 4

    /// The candidacy reads and the bounded scan.
    private let pointer: LatestEventPointer

    /// The job for `ownUser`'s store, with the summary projection's payload source, preview words and scan limits
    /// (the summary's own, `standard` in production).
    package init(
        ownUser: UserId, plaintext: any RelationPlaintextSource, previewWords: ProjectionVocabulary, limits: LatestEventLimits = .standard
    ) {
        pointer = LatestEventPointer(reading: LatestEventReading(ownUser: ownUser, plaintext: plaintext, words: previewWords), limits: limits)
    }

    /// Adds the mark that continues `room`'s scan below `key`.
    static func mark(room: RoomNid, below key: OrderKey, in txn: inout WriteTransaction) throws(StoreFailure) {
        try JobMarks.add(job: name, item: LatestScanMark(room: room, below: key).item, priority: MarkPriority(0), in: &txn)
    }

    /// The most urgent marks.
    package func prepareChunk(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JobChunkPlanning<[LatestScanMark]> {
        let marks = try JobMarks.next(job: Self.name, limit: Self.marksPerChunk, in: snapshot).compactMap { LatestScanMark(item: $0.item) }
        return marks.isEmpty ? .drained : .chunk(marks)
    }

    /// Nothing to do off the writer.
    package func compute(_ plan: [LatestScanMark]) async throws(JobFailure) -> [LatestScanMark] {
        plan
    }

    /// Scans one chunk below each mark and writes what it finds.
    package func commit(_ output: [LatestScanMark], in txn: inout WriteTransaction) throws(StoreFailure) -> JobOutcome {
        for mark in output {
            try JobMarks.remove(job: Self.name, item: mark.item, in: &txn)
            try advance(mark, in: &txn)
        }
        return .progressed(processed: output.count)
    }

    /// Scans one chunk of `mark`'s room: writes a found candidate, or leaves a mark at the next position.
    private func advance(_ mark: LatestScanMark, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard let stored = try txn.query(StoredRoomSummaryQuery.ofRoom, mark.room).first?.value(in: txn), stored.latest == .none,
            let main = try txn.query(MainSequenceQuery.ofRoom, mark.room).first?.sequence,
            case .interned(let roomId) = try txn.identifier(of: mark.room)
        else {
            return
        }
        switch try pointer.boundedScan(main, below: mark.below, limit: pointer.limits.fullScanChunk, in: txn) {
        case .found(let found):
            let shown = try pointer.shown(found, in: txn)
            let value = SummaryRowValue(
                room: stored.room, name: stored.name, avatar: stored.avatar, kind: stored.kind, directness: stored.directness,
                encryption: stored.encryption, latest: shown.item, preview: shown.preview, activity: stored.activity,
                sendQueue: stored.sendQueue, tags: stored.tags, predecessor: stored.predecessor, successor: stored.successor,
                health: stored.health)
            try RoomSummaryWrite.put(value, scopes: [.room(roomId)], in: &txn)
        case .reachedStart:
            return
        case .stopped(let last):
            try Self.mark(room: mark.room, below: last, in: &txn)
        }
    }
}

/// One `latestEventScan` mark: a room and the order key to continue below.
package struct LatestScanMark: Sendable, Hashable {
    /// The room.
    package let room: RoomNid
    /// The last item already read; the scan continues with older items.
    package let below: OrderKey

    /// A mark from its parts.
    init(room: RoomNid, below: OrderKey) {
        self.room = room
        self.below = below
    }

    /// The mark of a stored item; nil for bytes this build does not write.
    init?(item: [UInt8]) {
        guard item.count > 8 else {
            return nil
        }
        let raw = item.prefix(8).reduce(Int64(0)) { ($0 << 8) | Int64($1) }
        guard let room = try? RoomNid(raw), let key = try? OrderKey(bytes: Array(item.dropFirst(8))) else {
            return nil
        }
        self.room = room
        below = key
    }

    /// The stored item.
    var item: [UInt8] {
        PreviewSealing.rowKey(room) + below.bytes
    }
}

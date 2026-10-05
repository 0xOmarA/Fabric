internal import Foundation

/// One `applyState` transaction's reading of a spill file (DC 6.9): records are read on demand from the transaction's
/// cursor, one batch at a time, so a transaction that stops at its time bound has read only the records it applied,
/// never the rest of a 2,000-event chunk (attack R1-P6).
///
/// A reference type because it owns the open file handle, which it closes when it is released.
///
/// ```swift
/// guard case .opened(let reader) = try spill.open(from: cursor, limits: .standard) else { return .missing }
/// let batch = try reader.nextBatch()     // apply it, then read the next batch while time remains
/// if case .last = reader.position { ... }  // the snapshot's last record is applied
/// ```
final class SpillReader {
    /// The open file, positioned at `cursor`.
    private let handle: FileHandle
    /// The file's size, which the snapshot's last record ends at.
    private let size: UInt64
    /// The bounds of the transaction's chunk.
    private let limits: SnapshotChunkLimits
    /// The start of the next record, right after the last one read.
    private(set) var cursor: SpillCursor
    /// What this transaction has read so far, against the chunk's bounds.
    private var usage = SpillChunkUsage(events: 0, bytes: 0)

    /// A reader of `handle`, already positioned at `cursor` in a file of `size` bytes.
    private init(handle: FileHandle, size: UInt64, cursor: SpillCursor, limits: SnapshotChunkLimits) {
        self.handle = handle
        self.size = size
        self.cursor = cursor
        self.limits = limits
    }

    /// Closes the file.
    deinit {
        try? handle.close()
    }

    /// A reader of `handle` from `cursor`; a cursor past the end of the file is `malformed` (the file is not the one
    /// the cursor was recorded for), and the handle is closed when positioning fails.
    static func positioned(_ handle: FileHandle, at cursor: SpillCursor, limits: SnapshotChunkLimits) throws(SpillFailure)
        -> SpillReader
    {
        do {
            let size = try handle.seekToEnd()
            guard cursor.offset <= size else {
                throw SpillFailure.malformed
            }
            try handle.seek(toOffset: cursor.offset)
            return SpillReader(handle: handle, size: size, cursor: cursor, limits: limits)
        } catch {
            try? handle.close()
            throw error as? SpillFailure ?? SpillFailure(error)
        }
    }

    /// The next records: at most `limits.batch` of them, within the chunk's bounds of `limits.events` records and
    /// `limits.bytes` event bytes, but always one while this transaction has read none and the file has more; empty
    /// once a bound or the end of the file is reached.
    func nextBatch() throws(SpillFailure) -> [SpillRecord] {
        var batch: [SpillRecord] = []
        while batch.count < max(limits.batch, 1), let record = try nextRecord() {
            batch.append(record)
        }
        return batch
    }

    /// Whether records remain in the file after the last record read.
    var position: SpillChunkPosition {
        cursor.offset >= size ? .last : .more
    }

    /// The next record, or `nil` at a bound or at the end of the file. A record that would pass the byte bound is left
    /// unread (the file is positioned back at its start), so the next transaction begins with it.
    private func nextRecord() throws(SpillFailure) -> SpillRecord? {
        guard cursor.offset < size, usage.events < limits.events else {
            return nil
        }
        do {
            let header = [UInt8](try handle.read(upToCount: 4) ?? Data())
            guard header.count == 4 else {
                throw SpillFailure.malformed
            }
            let length = header.reduce(0) { ($0 << 8) | Int($1) }
            guard usage.events == 0 || usage.bytes + length <= limits.bytes else {
                try handle.seek(toOffset: cursor.offset)
                return nil
            }
            let body = [UInt8](try handle.read(upToCount: length) ?? Data())
            guard body.count == length else {
                throw SpillFailure.malformed
            }
            usage = SpillChunkUsage(events: usage.events + 1, bytes: usage.bytes + length)
            cursor = SpillCursor(offset: cursor.offset + UInt64(4 + length))
            return SpillRecord(bytes: body, end: cursor)
        } catch {
            throw error as? SpillFailure ?? SpillFailure(error)
        }
    }
}

/// What one transaction has read from a spill file.
private struct SpillChunkUsage {
    /// Records read.
    let events: Int
    /// Event bytes read, length prefixes excluded.
    let bytes: Int
}

/// A byte position in a spill file: the start of the next record to apply.
struct SpillCursor: Sendable, Hashable {
    /// The byte offset.
    let offset: UInt64

    /// The first record.
    static let start = SpillCursor(offset: 0)
}

/// One record of a spill file.
struct SpillRecord: Sendable, Equatable {
    /// The event's bytes.
    let bytes: [UInt8]
    /// The cursor right after the record.
    let end: SpillCursor
}

/// Whether the snapshot's last record has been read.
enum SpillChunkPosition: Sendable, Equatable {
    /// More records follow.
    case more
    /// The file ends after the last record read.
    case last
}

/// The bounds of one `applyState` transaction (DC 6.9: at most 2,000 state keys or 2 MiB; DC 17: under 50 ms).
///
/// The key and byte bounds cap what a transaction reads; the time bound stops it early, after whole batches of `batch`
/// events, once `time` has passed since its step began (the epoch check and opening the file included), so a slow disk,
/// a loaded machine or a debug build never stretches one transaction past the budget (attack R1-P6). Batches are small
/// so that the last one overshoots `time` by little; the rest of the 50 ms is left to the commit and the projection
/// pass, whose work grows with the keys the chunk wrote. The cursor then points at the first event not applied, and the
/// next transaction continues there.
struct SnapshotChunkLimits: Sendable, Hashable {
    /// The most events per chunk.
    let events: Int
    /// The most event bytes per chunk, unless one event alone is larger.
    let bytes: Int
    /// The events applied between two looks at the clock.
    let batch: Int
    /// The time after which a chunk applies no further batch.
    let time: Duration

    /// 2,000 keys or 2 MiB, batches of 25, 25 ms.
    static let standard = SnapshotChunkLimits(events: 2_000, bytes: 2 * 1_024 * 1_024, batch: 25, time: .milliseconds(25))
}

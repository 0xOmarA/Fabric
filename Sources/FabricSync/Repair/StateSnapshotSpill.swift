internal import FabricCore
internal import FabricStore
internal import Foundation

/// The spill file of one intent's `GET /rooms/{roomId}/state` snapshot: `staging/spill/intent-<id>.json`, one
/// fixed name per intent, overwritten by a retry (DC 6.9, backbone 2.1).
///
/// The file is scratch. It is written whole before any chunk reads it (to `<name>.partial`, then renamed), read
/// in chunks by byte cursor, and deleted after the snapshot's last chunk committed. An ownership acquisition
/// empties `staging/spill/`, so a reader that finds the file missing refetches the snapshot instead of reading
/// a file another process wrote (`snapshotMissing`, attacks R3-INTEGRITY-06, R3-PERFORMANCE-03).
///
/// Each event is one record: four big-endian length bytes, then the event's exact received bytes. A chunk
/// therefore parses only its own events, so a 20,000-member snapshot costs each transaction its own share of
/// the work (attack R1-P6).
///
/// ```swift
/// let spill = StateSnapshotSpill(paths: store.paths, intent: id)
/// let written = try spill.write(events.map(\.event.raw.bytes))
/// switch try spill.chunk(from: .start, limits: .standard) { ... }
/// ```
struct StateSnapshotSpill: Sendable {
    /// The complete file.
    let file: URL
    /// The file being written.
    private let partial: URL

    /// The spill file of `intent` under `paths`.
    init(paths: AccountPaths, intent: IntentID) {
        file = paths.spillFile(.intent(idBytes: intent.bytes))
        partial = paths.partialSpillFile(.intent(idBytes: intent.bytes))
    }

    /// Writes the records of `events` (each one event's bytes) and renames the file complete.
    func write(_ events: [[UInt8]]) throws(SpillFailure) -> SpilledSnapshot {
        let bytes = events.reduce(into: [UInt8]()) { output, event in
            let length = UInt32(truncatingIfNeeded: event.count)
            output.append(contentsOf: (0..<4).reversed().map { UInt8(truncatingIfNeeded: length >> (8 * UInt32($0))) })
            output.append(contentsOf: event)
        }
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(bytes).write(to: partial)
            if manager.fileExists(atPath: file.path(percentEncoded: false)) {
                try manager.removeItem(at: file)
            }
            try manager.moveItem(at: partial, to: file)
        } catch {
            throw SpillFailure(error)
        }
        return SpilledSnapshot(events: Int64(events.count), bytes: Int64(bytes.count))
    }

    /// The records from `cursor` on, at most `limits.events` of them and at most `limits.bytes` bytes of
    /// events, but always at least one; `missing` when the file is gone.
    func chunk(from cursor: SpillCursor, limits: SnapshotChunkLimits) throws(SpillFailure) -> SpillRead {
        guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else {
            return .missing
        }
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: file)
        } catch {
            return .missing
        }
        defer { try? handle.close() }
        do {
            let size = try handle.seekToEnd()
            guard cursor.offset <= size else {
                throw SpillFailure.malformed
            }
            try handle.seek(toOffset: cursor.offset)
            var records: [SpillRecord] = []
            var used = 0
            var offset = cursor.offset
            while offset < size, records.count < limits.events, records.isEmpty || used < limits.bytes {
                let header = [UInt8](try handle.read(upToCount: 4) ?? Data())
                guard header.count == 4 else {
                    throw SpillFailure.malformed
                }
                let length = header.reduce(0) { ($0 << 8) | Int($1) }
                guard records.isEmpty || used + length <= limits.bytes else {
                    break
                }
                let body = [UInt8](try handle.read(upToCount: length) ?? Data())
                guard body.count == length else {
                    throw SpillFailure.malformed
                }
                used += length
                offset += UInt64(4 + length)
                records.append(SpillRecord(bytes: body, end: SpillCursor(offset: offset)))
            }
            return .chunk(SpillChunk(records: records, fileSize: size))
        } catch let failure as SpillFailure {
            throw failure
        } catch {
            throw SpillFailure(error)
        }
    }

    /// Deletes the file; a file that is already gone is fine, and a failure leaves scratch that the next
    /// acquisition deletes.
    func delete() {
        try? FileManager.default.removeItem(at: file)
    }

    /// Whether the file exists.
    var exists: Bool {
        FileManager.default.fileExists(atPath: file.path(percentEncoded: false))
    }
}

/// A snapshot written to its spill file.
struct SpilledSnapshot: Sendable, Equatable {
    /// The number of events.
    let events: Int64
    /// The file's size.
    let bytes: Int64
}

/// A byte position in a spill file: the start of the next record to apply.
struct SpillCursor: Sendable, Hashable {
    /// The byte offset.
    let offset: UInt64

    /// The first record.
    static let start = SpillCursor(offset: 0)
}

/// The bounds of one `applyState` transaction (DC 6.9: at most 2,000 state keys or 2 MiB; DC 17: under 50 ms).
///
/// The key and byte bounds decide what a chunk reads; the time bound stops applying a chunk early, after
/// whole batches of `batch` events, once `time` has passed, so a slow disk, a loaded machine or a debug build
/// never stretches one transaction past the budget (attack R1-P6). The cursor then points at the first event
/// not applied, and the next transaction continues there.
struct SnapshotChunkLimits: Sendable, Hashable {
    /// The most events per chunk.
    let events: Int
    /// The most event bytes per chunk, unless one event alone is larger.
    let bytes: Int
    /// The events applied between two looks at the clock.
    let batch: Int
    /// The time after which a chunk applies no further batch.
    let time: Duration

    /// 2,000 keys or 2 MiB, batches of 100, 25 ms.
    static let standard = SnapshotChunkLimits(events: 2_000, bytes: 2 * 1_024 * 1_024, batch: 100, time: .milliseconds(25))
}

/// What a chunk read found.
enum SpillRead: Sendable, Equatable {
    /// The file is gone: the snapshot must be fetched again.
    case missing
    /// Records to apply.
    case chunk(SpillChunk)
}

/// One chunk of records.
struct SpillChunk: Sendable, Equatable {
    /// The records, in snapshot order.
    let records: [SpillRecord]
    /// The size of the file, which the last record of the snapshot ends at.
    let fileSize: UInt64

    /// Whether records remain in the file after the record ending at `cursor`.
    func position(after cursor: SpillCursor) -> SpillChunkPosition {
        cursor.offset >= fileSize ? .last : .more
    }
}

/// One record of a spill file.
struct SpillRecord: Sendable, Equatable {
    /// The event's bytes.
    let bytes: [UInt8]
    /// The cursor right after the record.
    let end: SpillCursor
}

/// Whether a chunk is the snapshot's last.
enum SpillChunkPosition: Sendable, Equatable {
    /// More records follow.
    case more
    /// The file ends after this chunk.
    case last
}

/// Why a spill file could not be written or read.
enum SpillFailure: Error, Sendable, Equatable {
    /// The disk is full.
    case diskFull
    /// Another file-system failure, with its code.
    case io(Int)
    /// The file does not hold whole records: written by another build or damaged.
    case malformed

    /// Classifies a Foundation error.
    init(_ error: any Error) {
        let ns = error as NSError
        let full = ns.domain == NSCocoaErrorDomain && ns.code == NSFileWriteOutOfSpaceError
        let posixFull = ns.domain == NSPOSIXErrorDomain && ns.code == Int(ENOSPC)
        self = full || posixFull ? .diskFull : .io(ns.code)
    }

    /// The failure class of a spill failure: a full disk, or a transient storage fault.
    var failureClass: FailureClass {
        switch self {
        case .diskFull: .storageFull
        case .io, .malformed: .storageTransient
        }
    }
}

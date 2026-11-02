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
/// Each event is one record: four big-endian length bytes, then the event's exact received bytes. A transaction
/// therefore reads and parses only the records it applies (`SpillReader`), so a 20,000-member snapshot costs each
/// transaction its own share of the work (attack R1-P6).
///
/// ```swift
/// let spill = StateSnapshotSpill(paths: store.paths, intent: id)
/// let written = try spill.write(events.map(\.event.raw.bytes))
/// switch try spill.open(from: .start, limits: .standard) { ... }
/// ```
struct StateSnapshotSpill: Sendable {
    /// The complete file.
    let file: URL
    /// The file being written.
    private let partial: URL
    /// `staging/spill/`, created when missing but never with the account directory (backbone 3.1).
    private let folder: AccountFolder

    /// The spill file of `intent` under `paths`.
    init(paths: AccountPaths, intent: IntentID) {
        file = paths.spillFile(.intent(idBytes: intent.bytes))
        partial = paths.partialSpillFile(.intent(idBytes: intent.bytes))
        folder = paths.spillFolder
    }

    /// Writes the records of `events` (each one event's bytes) and renames the file complete.
    func write(_ events: [[UInt8]]) throws(SpillFailure) -> SpilledSnapshot {
        let bytes = events.reduce(into: [UInt8]()) { output, event in
            let length = UInt32(truncatingIfNeeded: event.count)
            output.append(contentsOf: (0..<4).reversed().map { UInt8(truncatingIfNeeded: length >> (8 * UInt32($0))) })
            output.append(contentsOf: event)
        }
        do throws(AccountFolderFailure) {
            try folder.create(.standard)
        } catch {
            throw SpillFailure(error)
        }
        let manager = FileManager.default
        do {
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

    /// Opens the file for one `applyState` transaction, reading from `cursor` within the chunk bounds of `limits`;
    /// `missing` when the file is gone.
    func open(from cursor: SpillCursor, limits: SnapshotChunkLimits) throws(SpillFailure) -> SpillOpening {
        guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else {
            return .missing
        }
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: file)
        } catch {
            return .missing
        }
        return .opened(try SpillReader.positioned(handle, at: cursor, limits: limits))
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

/// What opening a spill file found.
enum SpillOpening {
    /// The file is gone: the snapshot must be fetched again.
    case missing
    /// The file, positioned at the requested cursor.
    case opened(SpillReader)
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

    /// Classifies a spill folder that could not be created: a missing account directory (retired by the logout
    /// journal's wipe) as the missing folder a write would have met.
    init(_ failure: AccountFolderFailure) {
        switch failure {
        case .diskFull: self = .diskFull
        case .accountDirectoryMissing: self = .io(NSFileNoSuchFileError)
        case .refused: self = .io(NSFileWriteUnknownError)
        }
    }

    /// The failure class of a spill failure: a full disk, or a transient storage fault.
    var failureClass: FailureClass {
        switch self {
        case .diskFull: .storageFull
        case .io, .malformed: .storageTransient
        }
    }
}

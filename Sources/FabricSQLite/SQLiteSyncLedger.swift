internal import Foundation
internal import SQLite3

/// What a file is to SQLite, read from the flags it was opened with: a durability check names the file whose sync
/// it expects (a power-safe commit syncs the write-ahead log, a checkpoint syncs the main file).
package enum SQLiteFileRole: Sendable, Hashable, CaseIterable {
    /// The database file itself (`SQLITE_OPEN_MAIN_DB`).
    case main
    /// The write-ahead log (`SQLITE_OPEN_WAL`).
    case wal
    /// A rollback journal (`SQLITE_OPEN_MAIN_JOURNAL`).
    case journal
    /// The super-journal of a multi-file transaction (`SQLITE_OPEN_SUPER_JOURNAL`).
    case superJournal
    /// A statement journal, temporary database or transient file; SQLite never syncs these for durability.
    case temporary
    /// The folder holding a file: the unix VFS syncs it after creating a journal or log, or after deleting a file
    /// with `syncDir`, so the directory entry survives power loss.
    case directory

    /// The role of a file SQLite opens with `flags`.
    init(openFlags flags: Int32) {
        self =
            if flags & SQLITE_OPEN_MAIN_DB != 0 {
                .main
            } else if flags & SQLITE_OPEN_WAL != 0 {
                .wal
            } else if flags & SQLITE_OPEN_MAIN_JOURNAL != 0 {
                .journal
            } else if flags & SQLITE_OPEN_SUPER_JOURNAL != 0 {
                .superJournal
            } else {
                .temporary
            }
    }
}

/// How hard a sync asks the disk to persist: `SQLITE_SYNC_FULL` is `F_FULLFSYNC` on macOS (a drive-cache flush),
/// `SQLITE_SYNC_NORMAL` a plain `fsync`. A file's durability (backbone 2.4) decides which one its commits issue.
package enum SQLiteSyncStrength: Sendable, Hashable {
    /// `SQLITE_SYNC_NORMAL`.
    case normal
    /// `SQLITE_SYNC_FULL`.
    case full
}

/// Whether a sync must also persist the file's metadata (its size): `SQLITE_SYNC_DATAONLY` says the size did not
/// change in a way that matters.
package enum SQLiteSyncScope: Sendable, Hashable {
    /// Data and metadata.
    case dataAndMetadata
    /// Data only (`SQLITE_SYNC_DATAONLY`).
    case dataOnly
}

/// The flags of one `xSync` call, split into the two independent questions SQLite's bit field answers.
package struct SQLiteSyncFlags: Sendable, Hashable {
    /// Normal or full.
    package let strength: SQLiteSyncStrength
    /// With or without metadata.
    package let scope: SQLiteSyncScope

    /// Flags from their parts.
    package init(strength: SQLiteSyncStrength, scope: SQLiteSyncScope) {
        self.strength = strength
        self.scope = scope
    }

    /// The flags SQLite passed to `xSync`: the low bits are `SQLITE_SYNC_NORMAL` (2) or `SQLITE_SYNC_FULL` (3),
    /// `SQLITE_SYNC_DATAONLY` (0x10) is separate.
    init(code: Int32) {
        strength = code & 0x0F == SQLITE_SYNC_FULL ? .full : .normal
        scope = code & SQLITE_SYNC_DATAONLY != 0 ? .dataOnly : .dataAndMetadata
    }
}

/// What one counted call of the test VFS did to a file of a world.
package enum SQLiteIOOperation: Sendable, Hashable {
    /// `xWrite` of `bytes` bytes at `offset`.
    case write(offset: Int64, bytes: Int)
    /// `xTruncate` to `size` bytes.
    case truncate(size: Int64)
    /// `xSync`; the test VFS records it and does not flush.
    case sync(SQLiteSyncFlags)
    /// The VFS's `xDelete` of the file.
    case delete
    /// The file was renamed to this name from `source` (relative to the world's root), outside SQLite: the search
    /// file's key change (DC 2.8.9). A power cut loses it unless a sync of its folder followed.
    case rename(source: String)
}

/// What became of a counted call: the world's faults decide it.
package enum SQLiteIOOutcome: Sendable, Hashable {
    /// Forwarded to the unix VFS (a sync is recorded and skipped, which counts as performed).
    case performed
    /// Failed with this SQLite result code by an armed fault; nothing reached the file.
    case failed(code: Int32)
    /// The world was dead (killed at or before this call); nothing reached the file and SQLite saw an I/O error.
    case dropped
}

/// One counted call: the mutating I/O of a world in the order the VFS saw it.
package struct SQLiteIOEvent: Sendable, Hashable {
    /// Its place among the world's counted calls, from 1.
    package let ordinal: SQLiteIOOrdinal
    /// The file, relative to the world's root (`accounts/<key>/store.sqlite-wal`).
    package let file: String
    /// The file's role; `.directory` for the folder sync the unix VFS attaches to a journal's first sync or to a
    /// delete with `syncDir`.
    package let role: SQLiteFileRole
    /// The call.
    package let operation: SQLiteIOOperation
    /// Its outcome.
    package let outcome: SQLiteIOOutcome
}

/// The position of a counted call among a world's mutating I/O (writes, truncates, syncs and deletes), from 1:
/// faults are armed by it, and a dry run's last ordinal lists every point a fault matrix covers.
package struct SQLiteIOOrdinal: Sendable, Hashable, Comparable, CustomStringConvertible {
    /// The position, at least 1.
    package let value: Int

    /// The ordinal `value`; nil below 1, which names no call.
    package init?(_ value: Int) {
        guard value >= 1 else {
            return nil
        }
        self.value = value
    }

    /// The first call.
    package static let first = SQLiteIOOrdinal(unchecked: 1)

    /// An ordinal the caller already knows is at least 1.
    private init(unchecked value: Int) {
        self.value = value
    }

    /// The ordinal after this one (the last representable one stays put rather than trap).
    package var next: SQLiteIOOrdinal {
        let (following, overflowed) = value.addingReportingOverflow(1)
        return SQLiteIOOrdinal(unchecked: overflowed ? value : following)
    }

    /// Orders by position.
    package static func < (lhs: SQLiteIOOrdinal, rhs: SQLiteIOOrdinal) -> Bool { lhs.value < rhs.value }

    /// `#n`.
    package var description: String { "#\(value)" }
}

/// The I/O a world's files received, in order: the durability oracle of tests (docs/TESTING.md "Stores"). A test
/// reads it before and after an action and compares `since(_:)`, so parallel tests never see each other's I/O.
///
/// ```swift
/// let before = world.ledger
/// try await writer.insertProbe(label: "one")
/// #expect(world.ledger.since(before).syncs(of: .wal, strength: .full) == 1)
/// ```
package struct SQLiteSyncLedger: Sendable, Hashable {
    /// Every counted call in order. A directory sync carries the ordinal of the call it belongs to.
    package let events: [SQLiteIOEvent]

    /// A ledger of `events`.
    package init(events: [SQLiteIOEvent]) {
        self.events = events
    }

    /// The calls after those of `earlier`, a ledger read from the same world before.
    package func since(_ earlier: SQLiteSyncLedger) -> SQLiteSyncLedger {
        SQLiteSyncLedger(events: Array(events.dropFirst(earlier.events.count)))
    }

    /// The syncs performed, in order.
    package var syncs: [SQLiteIOEvent] {
        events.filter { event in
            if case .sync = event.operation, event.outcome == .performed { true } else { false }
        }
    }

    /// How many performed syncs of files with `role` asked for `strength`.
    package func syncs(of role: SQLiteFileRole, strength: SQLiteSyncStrength) -> Int {
        syncs.count { event in
            if case .sync(let flags) = event.operation { event.role == role && flags.strength == strength } else { false }
        }
    }

    /// How many performed syncs files with `role` received, of either strength.
    package func syncs(of role: SQLiteFileRole) -> Int {
        syncs.count { $0.role == role }
    }

    /// How many performed writes files with `role` received.
    package func writes(to role: SQLiteFileRole) -> Int {
        events.count { event in
            if case .write = event.operation { event.role == role && event.outcome == .performed } else { false }
        }
    }

    /// The bytes performed writes put into files with `role`.
    package func bytesWritten(to role: SQLiteFileRole) -> Int {
        events.reduce(0) { total, event in
            if case .write(_, let bytes) = event.operation, event.role == role, event.outcome == .performed {
                total + bytes
            } else {
                total
            }
        }
    }

    /// The ordinal of the last counted call; nil when the world saw none. A fault matrix arms each ordinal from
    /// `.first` up to this one.
    package var lastOrdinal: SQLiteIOOrdinal? {
        events.last?.ordinal
    }
}

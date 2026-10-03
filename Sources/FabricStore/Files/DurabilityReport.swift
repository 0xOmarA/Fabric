internal import FabricSQLite

/// The durability pragmas a writer connection reports, read back from SQLite (the store probe of BB-A5,
/// BB-A23 and `durabilityPragmasMatchFileKind`, DC 20.2).
///
/// A weaker oracle: it shows what the connection is configured to do, not that a commit reached the disk.
package struct DurabilityReport: Sendable, Equatable {
    /// `PRAGMA journal_mode`.
    package let journalMode: JournalMode
    /// `PRAGMA synchronous`.
    package let synchronous: SynchronousLevel
    /// `PRAGMA fullfsync`.
    package let fullfsync: PragmaFlag
    /// `PRAGMA checkpoint_fullfsync`.
    package let checkpointFullfsync: PragmaFlag

    /// The report a connection of `durability` must give (backbone 2.4).
    package static func expected(for durability: StoreDurability) -> DurabilityReport {
        switch durability {
        case .powerSafe:
            DurabilityReport(journalMode: .wal, synchronous: .full, fullfsync: .enabled, checkpointFullfsync: .enabled)
        case .crashSafe:
            DurabilityReport(journalMode: .wal, synchronous: .normal, fullfsync: .disabled, checkpointFullfsync: .enabled)
        }
    }

    /// A report from its parts.
    package init(journalMode: JournalMode, synchronous: SynchronousLevel, fullfsync: PragmaFlag, checkpointFullfsync: PragmaFlag)
    {
        self.journalMode = journalMode
        self.synchronous = synchronous
        self.fullfsync = fullfsync
        self.checkpointFullfsync = checkpointFullfsync
    }

    /// Reads the pragmas of `connection`.
    static func read(_ connection: SQLiteConnection) throws(StoreFailure) -> DurabilityReport {
        DurabilityReport(
            journalMode: JournalMode(try StatementRunner.scalar("PRAGMA journal_mode", on: connection)),
            synchronous: SynchronousLevel(try StatementRunner.scalar("PRAGMA synchronous", on: connection)),
            fullfsync: PragmaFlag(try StatementRunner.scalar("PRAGMA fullfsync", on: connection)),
            checkpointFullfsync: PragmaFlag(try StatementRunner.scalar("PRAGMA checkpoint_fullfsync", on: connection)))
    }
}

/// `PRAGMA journal_mode` values that matter to Fabric.
package enum JournalMode: Sendable, Hashable {
    /// Write-ahead logging, the only mode Fabric writes in.
    case wal
    /// Any other mode, by name.
    case other(String)
    /// The pragma did not return text.
    case unreadable

    /// Decodes the pragma's text.
    init(_ value: SQLiteValue) {
        switch value {
        case .text("wal"): self = .wal
        case .text(let other): self = .other(other)
        case .integer, .real, .blob, .null: self = .unreadable
        }
    }
}

/// `PRAGMA synchronous` levels.
package enum SynchronousLevel: Sendable, Hashable {
    /// 0.
    case off
    /// 1.
    case normal
    /// 2.
    case full
    /// 3.
    case extra
    /// An integer outside SQLite's documented range.
    case unrecognised(Int64)
    /// The pragma did not return an integer.
    case unreadable

    /// Decodes the pragma's integer.
    init(_ value: SQLiteValue) {
        switch value {
        case .integer(0): self = .off
        case .integer(1): self = .normal
        case .integer(2): self = .full
        case .integer(3): self = .extra
        case .integer(let other): self = .unrecognised(other)
        case .real, .text, .blob, .null: self = .unreadable
        }
    }
}

/// A boolean pragma's state.
package enum PragmaFlag: Sendable, Hashable {
    /// 1.
    case enabled
    /// 0.
    case disabled

    /// Decodes the pragma's integer; anything but 1 reads as disabled.
    init(_ value: SQLiteValue) {
        self = value == .integer(1) ? .enabled : .disabled
    }
}

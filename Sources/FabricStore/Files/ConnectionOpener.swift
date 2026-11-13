internal import FabricCore
package import FabricSQLite
internal import Foundation

/// Per-process connection settings (DC 2.1): the sizes of the role's connections, so the agent's footprint stays under
/// 40 MB (backbone 9.1), and whether they make their files' syncs (`StoreSyncs`, declared everywhere but in the test
/// host).
package struct ConnectionProfile: Sendable, Hashable {
    /// The sizes of a role's connections.
    package enum Sizes: Sendable, Hashable {
        /// The app: large caches and memory-mapped reads.
        case app
        /// The agent: small caches, no memory mapping (mapped pages count against its footprint).
        case agent
        /// The test host: between the two.
        case host
    }

    /// The sizes.
    package let sizes: Sizes
    /// Whether the connections make their files' syncs.
    package let syncs: StoreSyncs

    /// The app's profile.
    package static let app = ConnectionProfile(sizes: .app, syncs: .declared)
    /// The agent's profile.
    package static let agent = ConnectionProfile(sizes: .agent, syncs: .declared)
    /// The test host's profile, with every declared sync.
    package static let host = ConnectionProfile(sizes: .host, syncs: .declared)

    /// A profile of `sizes` making `syncs`.
    package init(sizes: Sizes, syncs: StoreSyncs) {
        self.sizes = sizes
        self.syncs = syncs
    }

    /// The profile of a process role, with every declared sync.
    package init(_ role: ProcessRole) {
        switch role {
        case .app: self = .app
        case .agent: self = .agent
        case .host: self = .host
        }
    }

    /// This profile's sizes making `syncs`.
    package func making(_ syncs: StoreSyncs) -> ConnectionProfile {
        ConnectionProfile(sizes: sizes, syncs: syncs)
    }

    /// `PRAGMA cache_size` of a connection, in KiB (negative pragma values are KiB).
    func cacheKibibytes(_ purpose: ConnectionPurpose) -> Int {
        switch (sizes, purpose) {
        case (.app, .writer), (.app, .checkpoint): 32 * 1024
        case (.app, .reader), (.app, .inspection): 16 * 1024
        case (.agent, .writer), (.agent, .checkpoint): 4 * 1024
        case (.agent, .reader), (.agent, .inspection): 2 * 1024
        case (.host, .writer), (.host, .checkpoint): 8 * 1024
        case (.host, .reader), (.host, .inspection): 4 * 1024
        }
    }

    /// `PRAGMA mmap_size` in bytes.
    var mmapBytes: Int {
        switch sizes {
        case .app: 256 * 1024 * 1024
        case .agent, .host: 0
        }
    }
}

/// What a connection is for; it fixes the connection's pragmas (DC 2.1).
enum ConnectionPurpose: Sendable, Hashable {
    /// The one writer of a file in this process.
    case writer
    /// A `query_only` snapshot reader.
    case reader
    /// A connection that only checkpoints, `busy_timeout = 0`: the background checkpointer's `PASSIVE` passes
    /// and the compaction job's `TRUNCATE` (attack R1-IC-13).
    case checkpoint
    /// A short-lived read of a file that must not be written at all (schema checks, corruption checks).
    case inspection
}

/// Opens connections with the settings of DC 2.1 applied before any statement and never changed afterwards.
///
/// A writer never checkpoints inside a commit (`wal_autocheckpoint = 0`): its owner hands the log's size to a
/// `BackgroundCheckpointer`, which checkpoints on a connection of its own between transactions, and
/// `journal_size_limit` caps the log file each time the log restarts.
struct ConnectionOpener: Sendable {
    /// The kind of file, which fixes its durability.
    let kind: StoreFileKind
    /// The process's sizes.
    let profile: ConnectionProfile
    /// Where the connections it opens and their statements are counted (`sqlite.connections`, `sqlite.statements`;
    /// backbone 6.4).
    let census: ResourceCensus
    /// What the statement caches of the connections it opens hold between them (`sqlite.statements.cached`,
    /// `sqlite.statementTexts`; CR-W13-133): one count per opener, so a pool's readers count a text once.
    let texts: CensusStatementTexts

    /// An opener of files of `kind` with `profile`'s sizes, counting in `census`.
    init(kind: StoreFileKind, profile: ConnectionProfile, census: ResourceCensus = .standalone()) {
        self.kind = kind
        self.profile = profile
        self.census = census
        texts = CensusStatementTexts(census: census)
    }

    /// Opens `url` for `purpose`.
    func open(_ url: URL, as purpose: ConnectionPurpose, mode: SQLiteOpenMode) throws(StoreFailure) -> SQLiteConnection {
        let connection: SQLiteConnection
        do {
            connection = try SQLiteConnection(path: url.path(percentEncoded: false), mode: mode, counting: census.sqliteCounting(texts: texts))
            _ = try connection.configure(.doubleQuotedStringsInDML, .off)
            _ = try connection.configure(.doubleQuotedStringsInDDL, .off)
            _ = try connection.configure(.defensive, .on)
            _ = try connection.configure(.trustedSchema, .off)
            _ = try connection.configure(.noCheckpointOnClose, purpose.noCheckpointOnClose)
            try connection.setBusyTimeout(milliseconds: purpose.busyTimeoutMilliseconds)
        } catch {
            throw StoreFailure(error)
        }
        #if DEBUG
            do {
                try TestProcessFileSystem.verify(connection, processRunsTests: SQLiteTestVFS.processRunsTests)
            } catch {
                connection.close()
                throw error
            }
        #endif
        try StatementRunner.script(
            """
            PRAGMA foreign_keys = OFF;
            PRAGMA temp_store = MEMORY;
            PRAGMA cache_size = -\(profile.cacheKibibytes(purpose));
            PRAGMA mmap_size = \(profile.mmapBytes);
            """, on: connection)
        switch purpose {
        case .writer:
            try enableWriteAheadLog(connection)
            try applyDurability(connection)
            try StatementRunner.script(
                """
                PRAGMA journal_size_limit = 67108864;
                PRAGMA wal_autocheckpoint = 0;
                PRAGMA query_only = 0;
                """, on: connection)
        case .checkpoint:
            try applyDurability(connection)
            try StatementRunner.script("PRAGMA wal_autocheckpoint = 0; PRAGMA query_only = 0;", on: connection)
        case .reader, .inspection:
            try StatementRunner.script("PRAGMA query_only = 1;", on: connection)
        }
        return connection
    }

    /// Switches the file to WAL; a file that refuses is reported, never used in another journal mode.
    private func enableWriteAheadLog(_ connection: SQLiteConnection) throws(StoreFailure) {
        guard try StatementRunner.scalar("PRAGMA journal_mode = WAL", on: connection) == .text("wal") else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the file refused journal_mode=WAL"))
        }
    }

    /// `synchronous`, `fullfsync` and `checkpoint_fullfsync` of the file's durability (backbone 2.4, F3), or none when
    /// the profile skips every sync (`StoreSyncs`, the test host only).
    private func applyDurability(_ connection: SQLiteConnection) throws(StoreFailure) {
        try StatementRunner.script(profile.syncs.durabilityPragmas(of: kind.durability), on: connection)
    }
}

extension ConnectionPurpose {
    /// Whether closing the connection is kept from checkpointing the WAL into the database file: only the
    /// writer and the checkpoint connection may write the file.
    fileprivate var noCheckpointOnClose: SQLiteSwitch {
        switch self {
        case .writer, .checkpoint: .off
        case .reader, .inspection: .on
        }
    }

    /// `busy_timeout` (DC 2.1): 5 s for the writer, 1 s for readers, 0 for checkpoint connections.
    fileprivate var busyTimeoutMilliseconds: Int32 {
        switch self {
        case .writer: 5000
        case .reader, .inspection: 1000
        case .checkpoint: 0
        }
    }
}

/// The debug check that a test process's store connections run on the test VFS (docs/TESTING.md "Stores"): its
/// durability is asserted through the VFS's sync ledger, and a connection on the plain unix VFS would flush to the
/// disk on every commit, making the test slow and its time depend on the machine's load.
package enum TestProcessFileSystem {
    /// Refuses `connection` when the process runs tests and the connection is not on the test VFS.
    package static func verify(_ connection: SQLiteConnection, processRunsTests: Bool) throws(StoreFailure) {
        guard processRunsTests else {
            return
        }
        let name: String
        do {
            name = try connection.fileSystemName()
        } catch {
            throw StoreFailure(error)
        }
        guard name == SQLiteTestVFS.name else {
            throw .constraint(
                ConstraintName(
                    kind: .storeInvariant,
                    detail: "a test process opened a store connection on the \(name) VFS instead of \(SQLiteTestVFS.name)"))
        }
    }
}

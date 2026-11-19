internal import FabricCore
package import FabricSQLite
internal import Foundation
internal import os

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

/// What a connection is for; it fixes the connection's pragmas and how SQLite opens the file (DC 2.1).
///
/// Only a `writer` and a `checkpoint` connection may write a file, each under the `WriteGrant` that lets this process
/// write it. A `reader` and an `inspection` of an account store open it with `SQLITE_OPEN_READONLY`: the kernel refuses
/// every write through them, so no statement, `PRAGMA`, checkpoint, journal recovery or close on them can change the
/// store, whoever owns it (`PRAGMA query_only` alone can be switched off, and a checkpoint ignores it). Those of a shared
/// file open it read-write and `query_only`, as its writers in every process do, so the first connection after a crash
/// rolls a hot journal back.
enum ConnectionPurpose: Sendable {
    /// The one writer of a file in this process, under `grant`; `creation` says whether a missing file is created.
    case writer(WriteGrant, creation: FileCreation = .existingFile)
    /// A `query_only` snapshot reader.
    case reader
    /// A connection that only checkpoints, `busy_timeout = 0`, under `grant`: the background checkpointer's `PASSIVE`
    /// passes and the compaction job's `TRUNCATE` (attack R1-IC-13).
    case checkpoint(WriteGrant)
    /// A short-lived read of a file that must not be written at all (schema checks, corruption checks).
    case inspection

    /// How SQLite opens a file of `kind` for this purpose.
    func openMode(of kind: StoreFileKind) -> SQLiteOpenMode {
        switch (self, kind) {
        case (.writer(_, .createIfMissing), _): .createIfMissing
        case (.writer(_, .existingFile), _), (.checkpoint, _): .existingOnly
        case (.reader, .accountStore), (.inspection, .accountStore): .readOnly
        case (.reader, .inbox), (.reader, .registry), (.reader, .agentStatus), (.reader, .uiState), (.inspection, .inbox),
            (.inspection, .registry), (.inspection, .agentStatus), (.inspection, .uiState):
            .existingOnly
        }
    }

    /// The grant a purpose that writes the file holds; none for one that only reads it.
    var grant: WriteGrant? {
        switch self {
        case .writer(let grant, _), .checkpoint(let grant): grant
        case .reader, .inspection: nil
        }
    }
}

/// Whether a writer's open creates a missing file.
enum FileCreation: Sendable, Equatable {
    /// The file must exist; a missing one fails with `cannotOpen`.
    case existingFile
    /// A missing file is created.
    case createIfMissing
}

/// What lets a connection write a store file (backbone 3.2), checked by `ConnectionOpener` before SQLite opens the file
/// for writing, so a process that does not own an account can hold only read-only connections on its store.
///
/// An account store is written only by the process holding the account's `owner.lock`: its lease's writer and
/// checkpoints, and the acquisition that bumps the generation under the lock. Before the store exists, its creator writes
/// it under its `.creating` name, which no other process opens. The shared files (inbox, registry, agent status, UI
/// state) have a writer in every process by design, coordinated by SQLite's own locks. The statement-plan probe writes a
/// scratch database that is no account's store.
package struct WriteGrant: Sendable {
    /// What the grant rests on.
    private let basis: Basis

    /// This process holds `paths`' `owner.lock` through `lock`.
    static func owner(_ paths: AccountPaths, _ lock: LockDescriptor) -> WriteGrant {
        WriteGrant(basis: .owner(paths, lock))
    }

    /// The store of `paths` is being created under `paths.creatingStore`.
    static func creation(_ paths: AccountPaths) -> WriteGrant {
        WriteGrant(basis: .creation(paths))
    }

    /// One of the shared files, written by every process.
    package static let sharedFile = WriteGrant(basis: .sharedFile)

    /// A scratch database with the account store's settings that is not an account store.
    static let scratch = WriteGrant(basis: .scratch)

    /// What a grant rests on.
    private enum Basis: Sendable {
        /// The held owner lock of an account.
        case owner(AccountPaths, LockDescriptor)
        /// A store's creation.
        case creation(AccountPaths)
        /// A shared file.
        case sharedFile
        /// A scratch database.
        case scratch
    }

    /// Whether this grant lets a connection write `url`, a file of `kind`: an account store's owner grant only while its
    /// lock is held and for that account's store, a creation grant only for the `.creating` file, the shared grant only
    /// for a shared file, the scratch grant only for a file that is not named as an account store is.
    func admits(writing url: URL, of kind: StoreFileKind) -> Bool {
        switch (kind, basis) {
        case (.accountStore, .owner(let paths, let lock)):
            return Self.same(url, paths.store) && lock.holds(paths.ownerLock)
        case (.accountStore, .creation(let paths)):
            return Self.same(url, paths.creatingStore)
        case (.accountStore, .scratch):
            return !Self.storeNames.contains(url.lastPathComponent)
        case (.inbox, .sharedFile), (.registry, .sharedFile), (.agentStatus, .sharedFile), (.uiState, .sharedFile):
            return true
        case (.accountStore, .sharedFile), (.inbox, _), (.registry, _), (.agentStatus, _), (.uiState, _):
            return false
        }
    }

    /// The file names of an account store, created and in place.
    private static let storeNames: Set<String> = ["store.sqlite", "store.sqlite.creating"]

    /// Whether `url` and `other` name the same path.
    private static func same(_ url: URL, _ other: URL) -> Bool {
        url.standardizedFileURL.path(percentEncoded: false) == other.standardizedFileURL.path(percentEncoded: false)
    }
}

/// Opens connections with the settings of DC 2.1 applied before any statement and never changed afterwards.
///
/// A writer never checkpoints inside a commit (`wal_autocheckpoint = 0`): its owner hands the log's size to a
/// `BackgroundCheckpointer`, which checkpoints on a connection of its own between transactions, and
/// `journal_size_limit` caps the log file each time the log restarts.
///
/// Every connection that writes (the writer and the checkpoint connection) runs with `secure_delete = ON` (DC 2.1):
/// SQLite overwrites with zeros the bytes a delete or an update frees, in the page and on pages it puts on the
/// freelist, so a removed message, a removed reaction's emoji or a replaced name leaves no copy in the file. `FAST`
/// is not enough: it leaves the content of freed overflow pages, which holds every row over about 4 KiB (a long
/// message), on the freelist. A file attached to a writer (the search file) takes the setting at `ATTACH`.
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
    /// The search file every connection attaches as `search` (DC 2.8), nil for none: with one, the connection runs on
    /// the sealed-page layer, which passes the store's own files through and refuses every file not registered.
    let searchFile: SearchFileAttachment?
    /// Whether a writer's attach creates a missing search file.
    let searchCreation: SearchFileCreation

    /// An opener of files of `kind` with `profile`'s sizes, counting in `census`, attaching `searchFile` when given.
    init(
        kind: StoreFileKind, profile: ConnectionProfile, census: ResourceCensus = .standalone(),
        searchFile: SearchFileAttachment? = nil, searchCreation: SearchFileCreation = .existingFile
    ) {
        self.kind = kind
        self.profile = profile
        self.census = census
        self.searchFile = searchFile
        self.searchCreation = searchCreation
        texts = CensusStatementTexts(census: census)
    }

    /// Opens `url` for `purpose`: an account store read-only for a reader or an inspection; any file for a writer or a
    /// checkpoint connection only when the purpose's grant admits writing it (`WriteGrant.admits`), which otherwise throws
    /// a `storeInvariant` constraint before SQLite opens anything.
    func open(_ url: URL, as purpose: ConnectionPurpose) throws(StoreFailure) -> SQLiteConnection {
        if let grant = purpose.grant, !grant.admits(writing: url, of: kind) {
            Log.store.fault("a read-write open of a store file was refused: this process may not write it")
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "a read-write connection without the grant to write the file"))
        }
        let mode = purpose.openMode(of: kind)
        if case .readOnly = mode {
            StoreLog.ensure(beside: url)
        }
        if let searchFile {
            try searchFile.register(store: url)
        }
        // With the search file, the folder is resolved and the connection opened with no link followed (DC 2.8.6).
        let path = searchFile == nil ? url.path(percentEncoded: false) : SealedPageVFS.resolvedPath(url)
        let connection: SQLiteConnection
        do {
            connection = try SQLiteConnection(
                path: path, mode: mode, fileSystem: searchFile == nil ? .processDefault : .sealedPages,
                counting: census.sqliteCounting(texts: texts))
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
                PRAGMA secure_delete = ON;
                PRAGMA query_only = 0;
                """, on: connection)
        case .checkpoint:
            try applyDurability(connection)
            try StatementRunner.script("PRAGMA wal_autocheckpoint = 0; PRAGMA secure_delete = ON; PRAGMA query_only = 0;", on: connection)
        case .reader, .inspection:
            break
        }
        if let searchFile {
            do {
                try searchFile.attach(to: connection, access: purpose.searchAccess(creation: searchCreation))
            } catch {
                connection.close()
                throw error
            }
        }
        switch purpose {
        case .reader, .inspection:
            // Last, after the search file's attachment created the reader's in-memory vocabulary table, which a
            // `query_only` connection refuses to create.
            try StatementRunner.script("PRAGMA query_only = 1;", on: connection)
        case .writer, .checkpoint:
            break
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
    /// How a connection for this purpose attaches the search file: a writer or a checkpoint connection for writing, a
    /// reader or an inspection for reading.
    fileprivate func searchAccess(creation: SearchFileCreation) -> SearchFileAccess {
        switch self {
        case .writer: .write(creation)
        case .checkpoint: .write(.existingFile)
        case .reader, .inspection: .read
        }
    }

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

/// The write-ahead log beside a store file, as a read-only connection needs it.
enum StoreLog {
    /// Makes an empty `-wal` beside `url` when `url` exists and has none. SQLite opens a write-ahead-log database
    /// read-only only when its log file exists (it makes the `-shm` itself), and a store's log is missing after its
    /// creation renamed it into place, until a writer opens it. An empty log holds no frames, so the database reads
    /// exactly as before; the creation is exclusive, so a log that exists, an owner's this instant, is never replaced.
    /// A failure is left to the open, which reports the file as it finds it.
    static func ensure(beside url: URL) {
        let path = url.path(percentEncoded: false)
        guard FileManager.default.fileExists(atPath: path), !FileManager.default.fileExists(atPath: path + "-wal") else {
            return
        }
        let log = URL(filePath: path + "-wal", directoryHint: .notDirectory)
        do {
            try Data().write(to: log, options: .withoutOverwriting)
            if let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] {
                try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: log.path(percentEncoded: false))
            }
        } catch {
            Log.store.debug("no empty log was made beside a store file: \(error.localizedDescription, privacy: .private)")
        }
    }
}

/// The debug check that a test process's store connections run on the test VFS (docs/TESTING.md "Stores"): its
/// durability is asserted through the VFS's sync ledger, and a connection on the plain unix VFS would flush to the
/// disk on every commit, making the test slow and its time depend on the machine's load.
package enum TestProcessFileSystem {
    /// Refuses `connection` when the process runs tests and the connection is not on the test VFS, directly or under the
    /// sealed-page layer (DC 2.8).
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
        let onTestFileSystem =
            name == SQLiteTestVFS.name || (name == SealedPageVFS.name && SealedPageVFS.baseFileSystemName == SQLiteTestVFS.name)
        guard onTestFileSystem else {
            throw .constraint(
                ConstraintName(
                    kind: .storeInvariant,
                    detail: "a test process opened a store connection on the \(name) VFS instead of \(SQLiteTestVFS.name)"))
        }
    }
}

package import FabricSQLite
package import Foundation

/// The search file attached to a store connection (DC 2.8): `search.sqlite` sealed page by page through
/// `SealedPageVFS`, attached as the schema `search` to a connection whose own store file the layer passes through.
///
/// `ConnectionOpener` uses it when it is given one: it registers both files, opens the connection on the layer and
/// attaches the file after the connection's pragmas, so every temporary file of that connection is refused (DC 2.8.6).
///
/// ```swift
/// let key = try PageKey(provider.derivedKey(.searchPages(generation: 1)))
/// let search = SearchFileAttachment(file: paths.searchFile, key: key, sealedBefore: 0)
/// ```
package struct SearchFileAttachment: Sendable {
    /// The schema name the file is attached under.
    package static let schema = "search"

    /// The search file.
    package let file: URL
    /// Its page key.
    package let key: PageKey
    /// The sealed writes already spent under `key` (the owner's stored count, DC 2.8.4).
    package let sealedBefore: UInt64

    /// The search file at `file`, sealed under `key`, `sealedBefore` writes spent.
    package init(file: URL, key: PageKey, sealedBefore: UInt64) {
        self.file = file
        self.key = key
        self.sealedBefore = sealedBefore
    }

    /// Registers the search file sealed and `store`, the file the connection opens, to pass through.
    package func register(store: URL) throws(StoreFailure) {
        do {
            try SealedPageVFS.registerClear(file: store)
            try SealedPageVFS.register(file: file, key: key, sealedBefore: sealedBefore)
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the search file could not be registered: \(error)"))
        }
    }

    /// Attaches the file to `connection`, which runs on `SealedPageVFS` with `temp_store = MEMORY`. A missing file is
    /// created for `.write(.createIfMissing)`: 4096-byte pages with 28 reserved bytes, in WAL before its first table.
    /// Refuses a connection whose temporary files would not stay in memory and a file whose layout is not the sealed one.
    package func attach(to connection: SQLiteConnection, access: SearchFileAccess) throws(StoreFailure) {
        let path = file.path(percentEncoded: false)
        let manager = FileManager.default
        guard try StatementRunner.scalar("PRAGMA temp_store", on: connection) == .integer(2) else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the search file needs temp_store = MEMORY"))
        }
        let new: Bool
        switch access {
        case .write(.createIfMissing):
            new = !manager.fileExists(atPath: path) || (try? manager.attributesOfItem(atPath: path)[.size] as? Int) == 0
            if !manager.fileExists(atPath: path), !manager.createFile(atPath: path, contents: nil) {
                throw .io(code: 14)
            }
        case .write(.existingFile):
            new = false
        case .read:
            new = false
            StoreLog.ensure(beside: file)
        }
        let quoted = path.replacing("'", with: "''")
        do {
            try connection.execute("ATTACH '\(quoted)' AS \(Self.schema)")
            if new {
                _ = try connection.reservedBytes(of: Self.schema, setting: Int32(28))
                try connection.execute("PRAGMA \(Self.schema).page_size = 4096")
            }
        } catch {
            throw StoreFailure(error)
        }
        if new {
            guard try StatementRunner.scalar("PRAGMA \(Self.schema).journal_mode = WAL", on: connection) == .text("wal") else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the search file refused journal_mode=WAL"))
            }
        }
        let reserved: Int32
        do {
            reserved = try connection.reservedBytes(of: Self.schema)
        } catch {
            throw StoreFailure(error)
        }
        guard reserved == 28, try StatementRunner.scalar("PRAGMA \(Self.schema).journal_mode", on: connection) == .text("wal")
        else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the search file is not in the sealed layout"))
        }
    }
}

/// How a connection attaches the search file.
package enum SearchFileAccess: Sendable, Equatable {
    /// It writes the file; `creation` says whether a missing one is made.
    case write(SearchFileCreation)
    /// It only reads the file, which must exist.
    case read
}

/// Whether a writer's attach makes a missing search file.
package enum SearchFileCreation: Sendable, Equatable {
    /// The file must exist.
    case existingFile
    /// A missing file is created.
    case createIfMissing
}

/// Connections with the search file attached on a scratch database that is not an account store, through
/// `ConnectionOpener` exactly as the store opens them: the probe of the attached pair and its tests.
package enum SearchFileScratch {
    /// The one writer of `store` (created if missing), with `search` attached for writing.
    package static func writer(
        _ store: URL, search: SearchFileAttachment, creation: SearchFileCreation = .createIfMissing,
        profile: ConnectionProfile = .host
    ) throws(StoreFailure) -> SQLiteConnection {
        try ConnectionOpener(kind: .accountStore, profile: profile, searchFile: search, searchCreation: creation)
            .open(store, as: .writer(.scratch, creation: .createIfMissing))
    }

    /// A read-only reader of `store`, with `search` attached for reading.
    package static func reader(_ store: URL, search: SearchFileAttachment, profile: ConnectionProfile = .host)
        throws(StoreFailure) -> SQLiteConnection
    {
        try ConnectionOpener(kind: .accountStore, profile: profile, searchFile: search).open(store, as: .reader)
    }

    /// A checkpoint connection of `store`, with `search` attached so it can checkpoint both files.
    package static func checkpointer(_ store: URL, search: SearchFileAttachment, profile: ConnectionProfile = .host)
        throws(StoreFailure) -> SQLiteConnection
    {
        try ConnectionOpener(kind: .accountStore, profile: profile, searchFile: search).open(store, as: .checkpoint(.scratch))
    }
}

/// The key change of the search file (DC 2.8.9): a whole new file under the next generation, then one rename.
package enum SearchFileKeyChange {
    /// Step 2: builds `next` under `key` from the search file attached to `source` as `search`, page by page through
    /// the layer (each page opened under the old key and sealed under the new one), checkpoints it into its database
    /// file with every sync, and closes it. A `next` left by an earlier attempt is replaced.
    package static func build(from source: SQLiteConnection, next: URL, key: PageKey) throws(StoreFailure) {
        try removeFiles(of: next)
        do {
            try SealedPageVFS.register(file: next, key: key, sealedBefore: 0)
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the next search file could not be registered: \(error)"))
        }
        defer { SealedPageVFS.forget(file: next) }
        let target: SQLiteConnection
        do {
            target = try SQLiteConnection(path: next.path(percentEncoded: false), mode: .createIfMissing, fileSystem: .sealedPages)
        } catch {
            throw StoreFailure(error)
        }
        defer { target.close() }
        do {
            _ = try target.reservedBytes(of: "main", setting: Int32(28))
            try target.execute(
                """
                PRAGMA page_size = 4096;
                PRAGMA temp_store = MEMORY;
                PRAGMA synchronous = FULL;
                PRAGMA fullfsync = 1;
                PRAGMA checkpoint_fullfsync = 1;
                """)
        } catch {
            throw StoreFailure(error)
        }
        guard try StatementRunner.scalar("PRAGMA journal_mode = WAL", on: target) == .text("wal") else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the next search file refused journal_mode=WAL"))
        }
        do {
            try source.backup(SearchFileAttachment.schema, into: target)
            try target.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        } catch {
            throw StoreFailure(error)
        }
    }

    /// Steps 3 and 4: with no connection holding `current` (every one detached or closed after a `TRUNCATE`
    /// checkpoint), deletes its log and shared memory, renames `next` over it in one step and syncs the folder.
    package static func swap(next: URL, into current: URL) throws(StoreFailure) {
        let manager = FileManager.default
        for suffix in ["-wal", "-shm"] {
            let path = current.path(percentEncoded: false) + suffix
            if manager.fileExists(atPath: path) {
                do {
                    try manager.removeItem(atPath: path)
                } catch {
                    throw .io(code: 10)
                }
            }
        }
        guard SealedPageVFS.replace(current, with: next) else {
            throw .io(code: 10)
        }
    }

    /// Which of `candidates` the database file `file` is sealed under: the key whose generation opens its page 1, nil
    /// when none does (DC 2.8.9). Decided by authentication, never guessed.
    package static func key(of file: URL, among candidates: [PageKey]) -> PageKey? {
        guard let handle = try? FileHandle(forReadingFrom: file) else {
            return nil
        }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 4096), data.count == 4096 else {
            return nil
        }
        let page = Array(data)
        return candidates.first { $0.opensFirstPage(page) }
    }

    /// Deletes `file` and its log and shared memory, if present.
    private static func removeFiles(of file: URL) throws(StoreFailure) {
        let manager = FileManager.default
        for suffix in ["", "-wal", "-shm", "-journal"] {
            let path = file.path(percentEncoded: false) + suffix
            guard manager.fileExists(atPath: path) else {
                continue
            }
            do {
                try manager.removeItem(atPath: path)
            } catch {
                throw .io(code: 10)
            }
        }
    }
}

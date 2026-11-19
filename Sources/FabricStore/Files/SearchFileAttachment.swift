internal import FabricCore
package import FabricSQLite
package import Foundation

/// The search file attached to a store connection (DC 2.8): `search.sqlite` sealed page by page through
/// `SealedPageVFS`, attached as the schema `search` to a connection whose own store file the layer passes through.
///
/// `ConnectionOpener` uses it when it is given one: it registers both files, opens the connection on the layer with
/// `SQLITE_OPEN_NOFOLLOW` and the folder resolved, and attaches the file after the connection's pragmas, so every
/// temporary file of that connection is refused (DC 2.8.6).
///
/// ```swift
/// let key = try PageKey(provider.derivedKey(.searchPages(generation: 1, salt: salt)))
/// let search = SearchFileAttachment(file: paths.searchFile, key: key, sealedBefore: 0)
/// ```
package struct SearchFileAttachment: Sendable {
    /// The schema name the file is attached under.
    package static let schema = "search"
    /// The reader's view of the index's word list (`docs/research/search-spelling-help.md` SP2): FTS5's `fts5vocab` over
    /// `search_text` in `col` mode, in the connection's in-memory temp schema, so nothing is stored and the list never
    /// leaves the sealed file except in memory. Every connection that attaches the file for reading creates it, before
    /// the connection turns `query_only`; `SearchFileWords` reads it.
    package static let vocabularyCreation = "CREATE VIRTUAL TABLE temp.search_vocab USING fts5vocab(search, search_text, col)"

    /// The search file.
    package let file: URL
    /// Its page key.
    package let key: PageKey
    /// The sealed writes already spent under `key` (the owner's stored count, DC 2.8.4).
    package let sealedBefore: UInt64
    /// The thresholds of the key's write budget.
    package let budget: SealedWriteBudget

    /// The search file at `file`, sealed under `key`, `sealedBefore` writes spent.
    package init(file: URL, key: PageKey, sealedBefore: UInt64, budget: SealedWriteBudget = .standard) {
        self.file = file
        self.key = key
        self.sealedBefore = sealedBefore
        self.budget = budget
    }

    /// The path the file is attached by: its folder resolved, its own name never followed.
    package var path: String { SealedPageVFS.resolvedPath(file) }

    /// Registers the search file sealed and `store`, the file the connection opens, to pass through. Refuses a search
    /// file that is a link, has another link or is the store itself (finding 1).
    package func register(store: URL) throws(StoreFailure) {
        do {
            try SealedPageVFS.registerClear(file: store)
            try SealedPageVFS.register(file: file, key: key, sealedBefore: sealedBefore, budget: budget)
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the search file could not be registered: \(error)"))
        }
    }

    /// Attaches the file to `connection`, which runs on `SealedPageVFS` with `temp_store = MEMORY`. A missing or empty
    /// file is created for `.write(.createIfMissing)` in the order of DC 2.8.1 (`create(on:)`). Refuses a connection
    /// whose temporary files would not stay in memory and a file whose layout is not the sealed one; then applies
    /// `SearchFileModule.attachedSettings` and registers the tokenizer `fabric`, so every connection that touches the
    /// file has it. A new file gets its tables too (`SearchFileModule.attachedCreation`, every statement naming the
    /// `search` schema) and its version (`user_version`), so nothing of it can land in the account store.
    package func attach(to connection: SQLiteConnection, access: SearchFileAccess) throws(StoreFailure) {
        let manager = FileManager.default
        guard try StatementRunner.scalar("PRAGMA temp_store", on: connection) == .integer(2) else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the search file needs temp_store = MEMORY"))
        }
        let isEmpty = (try? manager.attributesOfItem(atPath: path)[.size] as? Int) == 0
        let new: Bool
        switch access {
        case .write(.createIfMissing):
            let missing = !manager.fileExists(atPath: path)
            new = missing || isEmpty
            if missing, !manager.createFile(atPath: path, contents: nil) {
                throw .io(code: 14)
            }
        case .write(.existingFile):
            new = false
        case .read:
            new = false
            StoreLog.ensure(beside: URL(filePath: path))
        }
        let quoted = path.replacing("'", with: "''")
        do {
            try connection.execute("ATTACH '\(quoted)' AS \(Self.schema)")
            try connection.registerFabricText()
        } catch {
            throw StoreFailure(error)
        }
        if new {
            try Self.create(on: connection)
        }
        let reserved: Int32
        do {
            reserved = try connection.reservedBytes(of: Self.schema)
        } catch {
            throw StoreFailure(error)
        }
        guard reserved == 28, try StatementRunner.scalar("PRAGMA \(Self.schema).journal_mode", on: connection) == .text("wal"),
            try StatementRunner.scalar("PRAGMA \(Self.schema).auto_vacuum", on: connection) == .integer(2)
        else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the search file is not in the sealed layout"))
        }
        for setting in SearchFileModule.attachedSettings {
            try StatementRunner.script(setting + ";", on: connection)
        }
        do {
            try connection.registerFabricText()
        } catch {
            throw StoreFailure(error)
        }
        if case .read = access {
            try StatementRunner.script(Self.vocabularyCreation + ";", on: connection)
        }
    }

    /// Creates the empty attached file in the order of DC 2.8.1 and `SearchFileModule.creationSettings`: the page
    /// size, then the 28 reserved bytes (a file control, not SQL), then the journal in memory, `auto_vacuum =
    /// INCREMENTAL` and WAL, each checked, so no journal file is ever opened; then the module's tables
    /// (`attachedCreation`) and its version as the file's `user_version`, in one transaction.
    private static func create(on connection: SQLiteConnection) throws(StoreFailure) {
        let settings = SearchFileModule.creationSettings
        guard let pageSize = settings.first else {
            return
        }
        try StatementRunner.script(pageSize + ";", on: connection)
        do {
            _ = try connection.reservedBytes(of: schema, setting: Int32(28))
        } catch {
            throw StoreFailure(error)
        }
        for setting in settings.dropFirst() {
            guard let mode = setting.split(separator: "=").last?.trimmingCharacters(in: .whitespaces).lowercased(),
                setting.contains("journal_mode")
            else {
                try StatementRunner.script(setting + ";", on: connection)
                continue
            }
            guard try StatementRunner.scalar(setting, on: connection) == .text(mode) else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the search file refused journal_mode=\(mode)"))
            }
        }
        let tables = SearchFileModule.attachedCreation.map { $0 + ";" }.joined(separator: "\n")
        do {
            try connection.execute(
                "BEGIN;\n" + tables + "\nPRAGMA \(schema).user_version = \(SearchFileModule.currentVersion.value);\nCOMMIT;")
        } catch {
            try? connection.execute("ROLLBACK")
            throw StoreFailure(error)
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

    /// The search side's writing connection (`SearchFileConnection`) over `writer`, a connection from `writer(_:search:)`,
    /// its search log followed under `policy`.
    package static func searchConnection(
        wrapping writer: sending SQLiteConnection, store: URL, search: SearchFileAttachment, policy: CheckpointPolicy,
        profile: ConnectionProfile = .host, onSearchCheckpoint: (@Sendable (Int64) -> Void)? = nil
    ) throws(StoreFailure) -> SearchFileConnection {
        try SearchFileConnection(
            writer, store: store, attachment: search, grant: .scratch, profile: profile, census: .standalone(), policy: policy,
            onSearchCheckpoint: onSearchCheckpoint)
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

/// What the owner opens after `SearchFileKeyChange.settle`.
package enum SearchFileSettled: Sendable {
    /// `search.sqlite` is under this key (a `.next` that was the newer file has been renamed into place).
    case file(PageKey)
    /// `search.sqlite`'s page 1 opens under no candidate: it has no pages yet (open it under the stored key; the
    /// layer's own opening check decides), or it is damaged or under an unknown key (rebuild it under a new salt).
    case undecided
}

/// The key change of the search file (DC 2.8.9): a whole new file under the next generation and a new salt, built
/// while the current file is held exclusively, then one rename.
package enum SearchFileKeyChange {
    /// Steps 3 and 4. With the search side paused (step 1) and `pending` recorded (step 2), `source` (the writer's
    /// connection, with `search` attached) takes the current file exclusively, which fails with `busy` while any other
    /// connection, in any process, has it open; then the backup API copies it in one step into `next` under `key`,
    /// which is checkpointed and closed (SQLite deletes its WAL and `-shm`). A `next` left by an earlier attempt is
    /// deleted first.
    package static func build(from source: SQLiteConnection, next: URL, key: PageKey) throws(StoreFailure) {
        let schema = SearchFileAttachment.schema
        do {
            try source.execute("PRAGMA \(schema).locking_mode = EXCLUSIVE")
            // A write that changes nothing takes the file's write lock, which exclusive mode then keeps.
            try source.execute("BEGIN IMMEDIATE; PRAGMA \(schema).user_version = \(try userVersion(source)); COMMIT")
        } catch {
            try? source.execute("ROLLBACK")
            try? source.execute("PRAGMA \(SearchFileAttachment.schema).locking_mode = NORMAL")
            throw StoreFailure(error)
        }
        try removeFiles(of: next)
        do {
            try SealedPageVFS.register(file: next, key: key, sealedBefore: 0)
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the next search file could not be registered: \(error)"))
        }
        defer { SealedPageVFS.forget(file: next) }
        let target: SQLiteConnection
        do {
            target = try SQLiteConnection(path: SealedPageVFS.resolvedPath(next), mode: .createIfMissing, fileSystem: .sealedPages)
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
        guard try StatementRunner.scalar("PRAGMA journal_mode = MEMORY", on: target) == .text("memory"),
            try StatementRunner.scalar("PRAGMA journal_mode = WAL", on: target) == .text("wal")
        else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the next search file refused journal_mode=WAL"))
        }
        do {
            try source.backup(SearchFileAttachment.schema, into: target)
            try target.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        } catch {
            throw StoreFailure(error)
        }
    }

    /// Step 5's rename: once every connection detached the current file (SQLite deleted its WAL and `-shm` at the last
    /// close), renames `next` over `current` and syncs the folder. Refused (`busy`) while the current file's WAL or
    /// `-shm` exists.
    package static func swap(next: URL, into current: URL) throws(StoreFailure) {
        guard SealedPageVFS.replace(current, with: next) else {
            throw .busy
        }
    }

    /// The key whose page 1 of the database file `file` opens among `candidates` (or, when page 1 there is torn, its
    /// copy in the WAL beside it), read without SQLite (DC 2.8.7: a trial through SQLite could lose the log); nil when
    /// none does.
    package static func key(of file: URL, among candidates: [PageKey]) -> PageKey? {
        let path = SealedPageVFS.resolvedPath(file)
        return candidates.first { $0.opensFile(at: path) }
    }

    /// The open rule of DC 2.8.9: page 1 of `current` and of `next` tried under every candidate (the stored, pending
    /// and previous generation and salt); the newest generation that opens wins. A `next` wins only when it was closed
    /// cleanly (no WAL or `-shm` of its own left, so its one backup commit is wholly in its database file) and nothing
    /// holds `current` (no WAL or `-shm` beside it); it is then renamed into place. A `next` that does not win is
    /// deleted with its WAL and `-shm`.
    package static func settle(current: URL, next: URL, candidates: [PageKey]) throws(StoreFailure) -> SearchFileSettled {
        let newestFirst = candidates.sorted { $0.generation > $1.generation }
        let currentKey = key(of: current, among: newestFirst)
        let nextKey = key(of: next, among: newestFirst)
        let manager = FileManager.default
        let closed = { (file: URL) in
            let path = SealedPageVFS.resolvedPath(file)
            return !manager.fileExists(atPath: path + "-wal") && !manager.fileExists(atPath: path + "-shm")
        }
        if let nextKey, closed(next), closed(current), nextKey.generation > (currentKey?.generation ?? 0) {
            try swap(next: next, into: current)
            return .file(nextKey)
        }
        try removeFiles(of: next)
        return currentKey.map { .file($0) } ?? .undecided
    }

    /// The file side of throwing a search file away (the store side, `SearchFileGenerations.startNew` in FabricSearch,
    /// is recorded first): deletes `current` and a key change's `next`, each with its WAL, shared memory and journal,
    /// through the layer's base VFS, and forgets both files' registrations, so the new file is registered under its
    /// own key. Every connection must have detached the file first.
    package static func discard(current: URL, next: URL) throws(StoreFailure) {
        SealedPageVFS.forget(file: next)
        SealedPageVFS.forget(file: current)
        try removeFiles(of: next)
        try removeFiles(of: current)
    }

    /// The search file's `user_version`, written back unchanged to take its write lock.
    private static func userVersion(_ source: SQLiteConnection) throws(SQLiteFailure) -> Int64 {
        let statement = try source.prepareUncached("PRAGMA \(SearchFileAttachment.schema).user_version")
        guard case .row = try statement.step(), case .integer(let version) = statement.column(at: 0) else {
            return 0
        }
        return version
    }

    /// Deletes `file` and its WAL, shared memory and journal, if present, through the layer's base VFS.
    private static func removeFiles(of file: URL) throws(StoreFailure) {
        for suffix in ["-wal", "-shm", "-journal", ""] {
            let path = URL(filePath: SealedPageVFS.resolvedPath(file) + suffix)
            guard SealedPageVFS.delete(file: path) else {
                throw .io(code: 10)
            }
        }
    }
}

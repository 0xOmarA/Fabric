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

extension SearchFileAttachment {
    /// Discard the sealed index and all its sidecars before recreating it.
    package static func discard(_ file: URL) throws(StoreFailure) {
        SealedPageVFS.forget(file: file)
        for suffix in ["-wal", "-shm", "-journal", ""] {
            let path = URL(filePath: SealedPageVFS.resolvedPath(file) + suffix)
            guard SealedPageVFS.delete(file: path) else {
                throw .io(code: 10)
            }
        }
    }
}

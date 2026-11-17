import FabricCore
import FabricSQLite
@testable import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// The search file where it will live (search engine options 4.1; DC 3.6): created through its attachment with
/// `SearchFileModule.creationSettings` and `attachedCreation`, then attached as `search` to a connection of a real account
/// store opened by the production opener, with the FTS5 bridge registered on it. Through that attachment an insert,
/// a MATCH over `search.search_text` with `fabric_instances`, and a background pass of the search file's log alone.
/// Sealing is the file layer's to test; this is the bridge and the checkpointer in the attached configuration.
@Suite(.scratchDirectory)
struct SearchFileAttachedTests {
    /// Creates the search file at `url` as the app's creation path does, attached as `search` to a scratch main
    /// database beside it: settings, then the module's tables.
    private static func createSearchFile(at url: URL) throws {
        let scratch = url.deletingLastPathComponent().appending(path: "creator-\(url.lastPathComponent)")
        let creator = try SQLiteConnection(path: scratch.path(percentEncoded: false), mode: .createIfMissing)
        try creator.registerFabricText()
        try creator.execute("ATTACH DATABASE '\(url.path(percentEncoded: false).replacing("'", with: "''"))' AS search")
        for setting in SearchFileModule.creationSettings {
            try creator.execute(setting)
        }
        for statement in SearchFileModule.attachedCreation {
            try creator.execute(statement)
        }
        creator.close()
    }

    /// `ATTACH` of the search file, with the bridge registered first, as every connection that attaches it does.
    private static func attach(_ url: URL) -> @Sendable (SQLiteConnection) throws(SQLiteFailure) -> Void {
        let path = url.path(percentEncoded: false).split(separator: "'", omittingEmptySubsequences: false)
            .joined(separator: "''")
        return { connection throws(SQLiteFailure) in
            try connection.registerFabricText()
            try connection.execute("ATTACH DATABASE '\(path)' AS search")
            for setting in SearchFileModule.attachedSettings {
                try connection.execute(setting)
            }
        }
    }

    /// Every object of `schema` on `connection` as "type name", sorted.
    private static func objects(of schema: String, on connection: SQLiteConnection) throws -> [String] {
        let select = try connection.prepareUncached("SELECT type, name FROM \(schema).sqlite_schema ORDER BY type, name")
        var objects: [String] = []
        while try select.step() == .row {
            guard case .text(let type) = select.column(at: 0), case .text(let name) = select.column(at: 1) else {
                continue
            }
            objects.append(type + " " + name)
        }
        return objects
    }

    /// One pragma's value on `connection`.
    private static func pragma(_ name: String, on connection: SQLiteConnection) throws -> SQLiteValue {
        let select = try connection.prepareUncached("PRAGMA \(name)")
        _ = try select.step()
        return select.column(at: 0)
    }

    /// A copy of a fresh account store under another name, which the scratch grant may write.
    private static func accountCopy() throws -> URL {
        let fixture = try StoreFixture.fresh()
        let original = fixture.store.paths.store
        let storeFile = original.deletingLastPathComponent().appending(path: "account-copy.sqlite")
        for suffix in ["", "-wal"] where FileManager.default.fileExists(atPath: original.path(percentEncoded: false) + suffix) {
            try FileManager.default.copyItem(
                atPath: original.path(percentEncoded: false) + suffix, toPath: storeFile.path(percentEncoded: false) + suffix)
        }
        return storeFile
    }

    /// The search file created through its attachment to an account store's writer, as the file layer creates it (an
    /// empty file first, since the store's writer opens existing files only, then `creationSettings` and
    /// `attachedCreation`): the account store keeps exactly its own objects, its log (WAL)
    /// and its `auto_vacuum`, and the search file gets the sealed layout's settings and the same objects as the
    /// module's `creation` run on a main database. Fails if any creation statement or setting were left unqualified
    /// (a search table in the account store, or the store's log switched off WAL, which a crash would turn into lost
    /// data), or if the qualified lists created another schema.
    @Test func creationThroughTheAttachmentStaysInTheSearchFile() throws {
        // Arrange
        let storeFile = try Self.accountCopy()
        let folder = storeFile.deletingLastPathComponent()
        let reference = try SQLiteConnection(
            path: folder.appending(path: "reference.sqlite").path(percentEncoded: false), mode: .createIfMissing)
        try reference.registerFabricText()
        for statement in SearchFileModule.creation {
            try reference.execute("\(statement)")
        }
        let referenceObjects = try Self.objects(of: "main", on: reference)
        reference.close()
        let searchFile = folder.appending(path: "search.sqlite")
        try #require(FileManager.default.createFile(atPath: searchFile.path(percentEncoded: false), contents: nil))
        let writer = try ConnectionOpener(kind: .accountStore, profile: .host).open(storeFile, as: .writer(.scratch))
        try writer.registerFabricText()
        let storeObjects = try Self.objects(of: "main", on: writer)
        let storeVacuum = try Self.pragma("main.auto_vacuum", on: writer)
        let quoted = searchFile.path(percentEncoded: false).replacing("'", with: "''")
        try writer.execute("ATTACH DATABASE '\(quoted)' AS search")

        // Act
        for setting in SearchFileModule.creationSettings {
            try writer.execute(setting)
        }
        for statement in SearchFileModule.attachedCreation {
            try writer.execute(statement)
        }
        let storeAfter = try Self.objects(of: "main", on: writer)
        let searchObjects = try Self.objects(of: "search", on: writer)
        let settings = try ["main.journal_mode", "main.auto_vacuum", "search.journal_mode", "search.auto_vacuum", "search.page_size"]
            .map { try Self.pragma($0, on: writer) }
        writer.close()

        // Assert
        #expect(storeAfter == storeObjects)
        #expect(settings == [.text("wal"), storeVacuum, .text("wal"), .integer(2), .integer(4096)])
        #expect(searchObjects == referenceObjects)
        #expect(!searchObjects.isEmpty)
    }

    /// Every pragma the search file is created or attached with names the `search` schema, and every creation
    /// statement creates its table or index there: a setting or statement this build adds later is checked here too.
    /// Fails if one were unqualified (run on a store connection, `journal_mode` would take the account store off WAL,
    /// and a table would be created in the store).
    @Test func everySearchFileSettingAndStatementNamesTheSearchSchema() throws {
        // Arrange
        let settings = SearchFileModule.creationSettings + SearchFileModule.attachedSettings
        let statements = SearchFileModule.attachedCreation
        let heads = ["CREATE VIRTUAL TABLE search.", "CREATE TABLE search.", "CREATE UNIQUE INDEX search.", "CREATE INDEX search."]

        // Act
        let unqualifiedSettings = settings.filter { !$0.hasPrefix("PRAGMA search.") }
        let unqualifiedStatements = statements.filter { statement in !heads.contains { statement.hasPrefix($0) } }

        // Assert
        #expect(unqualifiedSettings.isEmpty)
        #expect(unqualifiedStatements.isEmpty)
        #expect(statements.count == SearchFileModule.creation.count)
    }

    /// The size of the file at `url`, 0 when it does not exist.
    private static func size(_ url: URL) -> Int64 {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
        return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// On an account store's writer connection with the search file attached: a row written through
    /// `search.search_text` is found by a MATCH whose instances name the colocated token's position; the WAL hook names
    /// the search file's commits `search`, so the checkpointer passes the search file's log alone and the store's
    /// database file and log stay as they were. Fails if the bridge were not usable on an attached schema (no such
    /// tokenizer, or no instances), if the hook reported the search file's commits as the store's (a pass of the store
    /// would run and change its files), or if the search pass did not reach the attached file. The account store is a
    /// copy of a real one under another name, so the production opener's scratch grant may write it without the owner's
    /// lock (it refuses `store.sqlite` itself); its schema and connection settings are the real ones.
    @Test func searchFileWorksAttachedToAnAccountStoreConnection() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let original = fixture.store.paths.store
        let storeFile = original.deletingLastPathComponent().appending(path: "account-copy.sqlite")
        for suffix in ["", "-wal"] where FileManager.default.fileExists(atPath: original.path(percentEncoded: false) + suffix) {
            try FileManager.default.copyItem(
                atPath: original.path(percentEncoded: false) + suffix, toPath: storeFile.path(percentEncoded: false) + suffix)
        }
        let searchFile = storeFile.deletingLastPathComponent().appending(path: "search.sqlite")
        try Self.createSearchFile(at: searchFile)
        let opener = ConnectionOpener(kind: .accountStore, profile: .host)
        let writer = try opener.open(storeFile, as: .writer(.scratch))
        try Self.attach(searchFile)(writer)
        try writer.execute("CREATE TABLE IF NOT EXISTS search_attached_probe (x)")
        try writer.execute("INSERT INTO main.search_attached_probe (x) VALUES (randomblob(5000))")
        let checkpointer = BackgroundCheckpointer(
            file: storeFile, kind: .accountStore, grant: .scratch, profile: .host,
            policy: .passive(after: try CheckpointThreshold(frames: 1)),
            search: .attach(SearchCheckpointAttachment(attach: Self.attach(searchFile), sealedWrites: { nil })))
        try writer.observeWALCommits { schema, frames in checkpointer.committed(schema, frames) }
        let storeBefore = (Self.size(storeFile), Self.size(URL(filePath: storeFile.path(percentEncoded: false) + "-wal")))

        // Act
        try writer.execute(
            "INSERT INTO search.search_text (rowid, t, f) VALUES (7, 'deploying\u{1F}\u{1D}\u{3}deploy\u{1F}plan', 'c:!a:fabric.test')")
        let select = try writer.prepareUncached(
            "SELECT rowid, fabric_instances(search_text) FROM search.search_text WHERE search_text MATCH ?1")
        try select.bind(.text("t : \"\u{3}deploy\" AND f : \"c:!a:fabric.test\""), at: 1)
        let step = try select.step()
        let rowid = select.column(at: 0)
        let instances = select.column(at: 1)
        try select.reset()
        let history = await checkpointer.settled()
        let storeAfter = (Self.size(storeFile), Self.size(URL(filePath: storeFile.path(percentEncoded: false) + "-wal")))
        checkpointer.stop()
        _ = await checkpointer.settled()
        writer.close()

        // Assert
        #expect(step == .row)
        #expect(rowid == .integer(7))
        #expect(instances == .blob([0, 0, 0, 0, 0, 0, 0, 1, 0, 1, 0, 0, 0, 0]))
        #expect(history.passes == 0)
        #expect(history.searchPasses >= 1)
        guard case .copied(let pass) = history.lastSearchPass else {
            Issue.record("the search file's pass did not run: \(String(describing: history.lastSearchPass))")
            return
        }
        #expect(pass.copiedFrames > 0)
        #expect(storeAfter == storeBefore)
        #expect(storeBefore.1 > 0)
    }
}

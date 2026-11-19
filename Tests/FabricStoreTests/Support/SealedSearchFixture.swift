import CryptoKit
import FabricSQLite
import FabricStore
import FabricTestScratch
import Foundation

/// A folder with a store-like file and a search file sealed through `SealedPageVFS` (DC 2.8), opened on SQLite
/// connections as the store's connections open them: the store file passed through, the search file attached as
/// `search`. The corpus is generated from a seed; no real message is used.
struct SealedSearchFolder {
    /// The folder.
    let folder: URL

    /// The store-like file a connection opens (not named as an account store, so the scratch grant may write it).
    var store: URL { folder.appending(path: "store-like.sqlite") }
    /// The sealed search file.
    var search: URL { folder.appending(path: "search.sqlite") }

    /// A new folder in the test's scratch directory.
    static func make(_ name: String) throws -> SealedSearchFolder {
        SealedSearchFolder(folder: try TestScratch.newFolder(named: name))
    }

    /// The same files under another folder (a power-cut image, a copy).
    func at(_ other: URL) -> SealedSearchFolder {
        SealedSearchFolder(folder: other)
    }

    /// A connection on the layer with the search file attached under `key`. A registration under another key is
    /// replaced, so a test can reopen under another key; one under the same key is kept, with its work.
    func open(
        key: PageKey, access: SearchFileAccess = .write(.createIfMissing), keepLogOnClose: Bool = false,
        sealedBefore: UInt64 = 0, budget: SealedWriteBudget = .standard
    ) throws -> SQLiteConnection {
        let attachment = SearchFileAttachment(file: search, key: key, sealedBefore: sealedBefore, budget: budget)
        do {
            try attachment.register(store: store)
        } catch {
            SealedPageVFS.forget(file: search)
            try attachment.register(store: store)
        }
        let connection = try SQLiteConnection(
            path: SealedPageVFS.resolvedPath(store), mode: .createIfMissing, fileSystem: .sealedPages)
        if keepLogOnClose {
            _ = try connection.configure(.noCheckpointOnClose, .on)
        }
        try connection.execute("PRAGMA temp_store = MEMORY; PRAGMA journal_mode = WAL; PRAGMA cache_size = -2048")
        do {
            try attachment.attach(to: connection, access: access)
        } catch {
            connection.close()
            throw error
        }
        return connection
    }

    /// The search file's tables: a record and an FTS5 index with positions, as the search file's schema has.
    static func createSchema(on connection: SQLiteConnection) throws {
        try connection.execute(
            """
            CREATE TABLE search.records (id INTEGER PRIMARY KEY, text TEXT NOT NULL);
            CREATE VIRTUAL TABLE search.docs USING fts5(body, detail=full);
            """)
    }

    /// Inserts the corpus rows `rows` in one transaction, or in the caller's when `inTransaction`.
    static func insert(_ rows: Range<Int>, on connection: SQLiteConnection, inTransaction: Bool = false) throws {
        if !inTransaction {
            try connection.execute("BEGIN IMMEDIATE")
        }
        let record = try connection.prepared("INSERT INTO search.records (id, text) VALUES (?, ?)")
        let document = try connection.prepared("INSERT INTO search.docs (rowid, body) VALUES (?, ?)")
        for row in rows {
            for statement in [record, document] {
                try statement.bind(.integer(Int64(row)), at: 1)
                try statement.bind(.text(SealedCorpus.text(row)), at: 2)
                _ = try statement.step()
                try statement.reset()
            }
        }
        if !inTransaction {
            try connection.execute("COMMIT")
        }
    }

    /// Every record, by id.
    static func records(on connection: SQLiteConnection) throws -> [Int64: String] {
        let statement = try connection.prepareUncached("SELECT id, text FROM search.records ORDER BY id")
        var rows: [Int64: String] = [:]
        while case .row = try statement.step() {
            if case .integer(let id) = statement.column(at: 0), case .text(let text) = statement.column(at: 1) {
                rows[id] = text
            }
        }
        return rows
    }

    /// The ids FTS5 finds for `word`.
    static func matches(_ word: String, on connection: SQLiteConnection) throws -> [Int64] {
        let statement = try connection.prepareUncached("SELECT rowid FROM search.docs WHERE docs MATCH ? ORDER BY rowid")
        try statement.bind(.text("\"\(word)\""), at: 1)
        var ids: [Int64] = []
        while case .row = try statement.step() {
            if case .integer(let id) = statement.column(at: 0) {
                ids.append(id)
            }
        }
        return ids
    }

    /// Both integrity checks of the search file: `PRAGMA integrity_check` says "ok" and FTS5's `integrity-check`
    /// passes. Throws what SQLite reports.
    static func integrityHolds(on connection: SQLiteConnection) throws -> Bool {
        let statement = try connection.prepareUncached("PRAGMA search.integrity_check")
        guard case .row = try statement.step(), statement.column(at: 0) == .text("ok") else {
            return false
        }
        try connection.execute("INSERT INTO search.docs (docs, rank) VALUES ('integrity-check', 1)")
        return true
    }

    /// One value of a one-row query.
    static func scalar(_ sql: String, on connection: SQLiteConnection) throws -> SQLiteValue {
        let statement = try connection.prepareUncached(sql)
        guard case .row = try statement.step() else {
            return .null
        }
        return statement.column(at: 0)
    }

    /// The SHA-256 of `url`'s bytes, nil when it does not exist.
    static func digest(_ url: URL) -> [UInt8]? {
        (try? Data(contentsOf: url)).map { Array(SHA256.hash(data: $0)) }
    }

    /// Every file in the folder, by name, with its bytes.
    func files() throws -> [String: Data] {
        var files: [String: Data] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)) {
            files[name] = try Data(contentsOf: folder.appending(path: name))
        }
        return files
    }

    /// The corpus words and record texts that appear in clear in some file of the folder, with the file.
    func plaintextFound(rows: Range<Int>) throws -> [String] {
        let needles = SealedCorpus.words + rows.map { String(SealedCorpus.text($0).prefix(40)) }
        var found: [String] = []
        for (name, bytes) in try files() {
            for needle in needles where bytes.range(of: Data(needle.utf8)) != nil {
                found.append("\(name): \(needle)")
            }
        }
        return found
    }

    /// The raw bytes of the search file's page `number` (from 1).
    func page(_ number: Int) throws -> [UInt8] {
        let bytes = try Data(contentsOf: search)
        return Array(bytes[(number - 1) * 4096 ..< number * 4096])
    }

    /// Replaces the search file's page `number` with `bytes`.
    func replacePage(_ number: Int, with bytes: [UInt8]) throws {
        var file = try Data(contentsOf: search)
        file.replaceSubrange((number - 1) * 4096 ..< number * 4096, with: bytes)
        try file.write(to: search)
    }

    /// The search file's page count.
    func pageCount() throws -> Int {
        try Data(contentsOf: search).count / 4096
    }

    /// Copies the folder to a new scratch folder.
    func copy(_ name: String) throws -> SealedSearchFolder {
        let target = try TestScratch.newFolder(named: name).appending(path: "copy")
        try FileManager.default.copyItem(at: folder, to: target)
        return at(target)
    }
}

/// Fixed keys for the tests.
enum SealedKeys {
    /// The page key of account `account` under `generation`, its bytes fixed by `account`.
    static func key(account: UInt8 = 1, generation: UInt32 = 1) -> PageKey {
        PageKey(key: SymmetricKey(data: [UInt8](repeating: account, count: 32)), generation: generation)
    }
}

/// A corpus generated from a seed: 240 made-up words of 7 to 11 letters that occur in no file by chance, and
/// sentences of eight of them.
enum SealedCorpus {
    /// The words.
    static let words: [String] = {
        var state: UInt64 = 1116
        func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var mixed = state
            mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
            mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
            return mixed ^ (mixed >> 31)
        }
        let consonants = Array("bcdfghjklmnprstvz")
        let vowels = Array("aeiou")
        var words: [String] = []
        var seen: Set<String> = []
        while words.count < 240 {
            let length = 7 + Int(next() % 5)
            let word = String((0 ..< length).map { index in
                index % 2 == 0
                    ? consonants[Int(next() % UInt64(consonants.count))] : vowels[Int(next() % UInt64(vowels.count))]
            })
            if seen.insert(word).inserted {
                words.append(word)
            }
        }
        return words
    }()

    /// The text of row `row`: eight words.
    static func text(_ row: Int) -> String {
        (0 ..< 8).map { words[(row &* 31 &+ $0 &* 7) % words.count] }.joined(separator: " ") + " \(row)"
    }
}

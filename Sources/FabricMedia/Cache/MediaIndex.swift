internal import FabricCore
import FabricSQLite
import Foundation
internal import os

/// `media-index.sqlite`: which cache files exist, their pool, size and content kind, and their LRU order
/// (ES 1.5.3).
///
/// Written only by the app's `DiskMediaCache` (the holder of `app.lock`), not fenced, and never needed for
/// correctness: a lost index only costs re-downloads, so the file is crash-safe (`synchronous = NORMAL`), its
/// checkpoints flush with `F_FULLFSYNC`, and a damaged file is started empty.
/// `access_seq` is a counter, not a clock, so LRU order needs no wall time. Not `Sendable`: the cache actor
/// owns its one connection.
final class MediaIndex {
    /// The connection.
    private let connection: SQLiteConnection
    /// The next access sequence number to hand out.
    private(set) var nextSequence: Int64

    /// Opens (creating when missing) the index at `url`. An index SQLite finds damaged (`SQLITE_CORRUPT`,
    /// `SQLITE_NOTADB`: a power cut during a checkpoint, a flipped header) is deleted with its log and started empty: the
    /// cached files it listed become files without rows, which the launch sweep deletes, and are fetched again when
    /// shown. Without this every picture and file of the account failed to load, and Clear Media Cache failed too,
    /// until the person deleted the folder by hand.
    init(url: URL) throws(MediaStorageFailure) {
        let opened: (connection: SQLiteConnection, next: Int64)
        do {
            opened = try Self.connect(url)
        } catch let failure as SQLiteFailure where failure.code == .corrupt || failure.code == .notADatabase {
            Log.media.error("the media index was damaged and is started empty: \(cases: failure)")
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(at: URL(filePath: url.path(percentEncoded: false) + suffix))
            }
            do {
                opened = try Self.connect(url)
            } catch {
                throw Self.storageFailure(error)
            }
        } catch {
            throw Self.storageFailure(error)
        }
        connection = opened.connection
        nextSequence = opened.next
    }

    /// A connection to the index at `url`, configured, its schema in place, and the next access sequence number; the
    /// connection is closed when a step after opening fails.
    private static func connect(_ url: URL) throws -> (connection: SQLiteConnection, next: Int64) {
        let connection = try SQLiteConnection(path: url.path(percentEncoded: false), mode: .createIfMissing)
        do {
            _ = try connection.configure(.doubleQuotedStringsInDML, .off)
            _ = try connection.configure(.doubleQuotedStringsInDDL, .off)
            _ = try connection.configure(.defensive, .on)
            _ = try connection.configure(.trustedSchema, .off)
            try connection.setBusyTimeout(milliseconds: 1_000)
            // A checkpoint flushes with F_FULLFSYNC, the write-order barrier a plain fsync does not give on macOS.
            try connection.execute("PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL; PRAGMA checkpoint_fullfsync = 1")
            try connection.execute(Self.schema)
            let statement = try connection.prepared("SELECT next_seq FROM media_meta WHERE id = 1")
            guard try statement.step() == .row, case .integer(let next) = statement.column(at: 0) else {
                throw MediaStorageFailure.io
            }
            return (connection, next)
        } catch {
            connection.close()
            throw error
        }
    }

    /// The storage failure of an open that failed with `error`.
    private static func storageFailure(_ error: any Error) -> MediaStorageFailure {
        switch error {
        case let failure as SQLiteFailure: MediaStorageFailure(failure)
        case let failure as MediaStorageFailure: failure
        default: .io
        }
    }

    /// Closes the connection.
    deinit {
        connection.close()
    }

    /// The row of `key`.
    func entry(_ key: MediaKeyDigest) throws(MediaStorageFailure) -> IndexedEntry? {
        try run { () throws(SQLiteFailure) -> IndexedEntry? in
            let statement = try connection.prepared("SELECT pool, bytes, content FROM media_entry WHERE key = ?1")
            try statement.bind(.blob(key.bytes), at: 1)
            guard try statement.step() == .row, case .integer(let pool) = statement.column(at: 0),
                case .integer(let bytes) = statement.column(at: 1), case .integer(let content) = statement.column(at: 2),
                let cachePool = CachePool(rawValue: pool), let cached = CachedContent(rawValue: content)
            else {
                return nil
            }
            return IndexedEntry(key: key, pool: cachePool, bytes: bytes, content: cached)
        }
    }

    /// Inserts or replaces the row of a file just installed, as the most recently used.
    func insert(_ entry: IndexedEntry) throws(MediaStorageFailure) {
        let sequence = takeSequence()
        try run { () throws(SQLiteFailure) in
            let statement = try connection.prepared(
                "INSERT OR REPLACE INTO media_entry (key, pool, bytes, content, access_seq) VALUES (?1, ?2, ?3, ?4, ?5)")
            try statement.bind(.blob(entry.key.bytes), at: 1)
            try statement.bind(.integer(entry.pool.rawValue), at: 2)
            try statement.bind(.integer(entry.bytes), at: 3)
            try statement.bind(.integer(entry.content.rawValue), at: 4)
            try statement.bind(.integer(sequence), at: 5)
            _ = try statement.step()
        }
    }

    /// Hands out the next access sequence number.
    func takeSequence() -> Int64 {
        let sequence = nextSequence
        nextSequence = nextSequence &+ 1
        return sequence
    }

    /// Writes batched access sequence numbers and the counter in one transaction.
    func recordAccesses(_ accesses: [MediaKeyDigest: Int64]) throws(MediaStorageFailure) {
        try transaction { () throws(SQLiteFailure) in
            for (key, sequence) in accesses {
                let statement = try connection.prepared("UPDATE media_entry SET access_seq = ?2 WHERE key = ?1")
                try statement.bind(.blob(key.bytes), at: 1)
                try statement.bind(.integer(sequence), at: 2)
                _ = try statement.step()
            }
            let meta = try connection.prepared("UPDATE media_meta SET next_seq = ?1 WHERE id = 1")
            try meta.bind(.integer(nextSequence), at: 1)
            _ = try meta.step()
        }
    }

    /// The bytes indexed in `pool`.
    func bytes(in pool: CachePool) throws(MediaStorageFailure) -> Int64 {
        try run { () throws(SQLiteFailure) -> Int64 in
            let statement = try connection.prepared("SELECT total(bytes) FROM media_entry WHERE pool = ?1")
            try statement.bind(.integer(pool.rawValue), at: 1)
            guard try statement.step() == .row else {
                return 0
            }
            switch statement.column(at: 0) {
            case .real(let total): return Int64(total)
            case .integer(let total): return total
            case .text, .blob, .null: return 0
            }
        }
    }

    /// Up to `limit` least recently used rows of `pool`.
    func leastRecentlyUsed(in pool: CachePool, limit: Int) throws(MediaStorageFailure) -> [IndexedEntry] {
        try run { () throws(SQLiteFailure) -> [IndexedEntry] in
            let statement = try connection.prepared(
                "SELECT key, bytes, content FROM media_entry WHERE pool = ?1 ORDER BY access_seq LIMIT ?2")
            try statement.bind(.integer(pool.rawValue), at: 1)
            try statement.bind(.integer(Int64(limit)), at: 2)
            var rows: [IndexedEntry] = []
            while try statement.step() == .row {
                guard case .blob(let key) = statement.column(at: 0), case .integer(let bytes) = statement.column(at: 1),
                    case .integer(let content) = statement.column(at: 2), let cached = CachedContent(rawValue: content)
                else {
                    continue
                }
                rows.append(IndexedEntry(key: MediaKeyDigest(bytes: key), pool: pool, bytes: bytes, content: cached))
            }
            return rows
        }
    }

    /// Every indexed key (the launch sweep).
    func allKeys() throws(MediaStorageFailure) -> Set<MediaKeyDigest> {
        try run { () throws(SQLiteFailure) -> Set<MediaKeyDigest> in
            let statement = try connection.prepared("SELECT key FROM media_entry")
            var keys: Set<MediaKeyDigest> = []
            while try statement.step() == .row {
                if case .blob(let key) = statement.column(at: 0) {
                    keys.insert(MediaKeyDigest(bytes: key))
                }
            }
            return keys
        }
    }

    /// Deletes the rows of `keys` in one transaction.
    func delete(_ keys: [MediaKeyDigest]) throws(MediaStorageFailure) {
        try transaction { () throws(SQLiteFailure) in
            for key in keys {
                let statement = try connection.prepared("DELETE FROM media_entry WHERE key = ?1")
                try statement.bind(.blob(key.bytes), at: 1)
                _ = try statement.step()
            }
        }
    }

    /// The number of indexed files, which `DiskMediaCache` counts in the census after each change.
    func entryCount() throws(MediaStorageFailure) -> Int {
        try run { () throws(SQLiteFailure) -> Int in
            let statement = try connection.prepared("SELECT count(*) FROM media_entry")
            guard try statement.step() == .row, case .integer(let count) = statement.column(at: 0) else {
                return 0
            }
            return Int(clamping: count)
        }
    }

    /// Deletes every row.
    func deleteAll() throws(MediaStorageFailure) {
        try run { () throws(SQLiteFailure) in
            try connection.execute("DELETE FROM media_entry")
        }
    }

    /// Runs `body`, classifying its SQLite failure.
    private func run<Value>(_ body: () throws(SQLiteFailure) -> Value) throws(MediaStorageFailure) -> Value {
        do {
            return try body()
        } catch {
            throw MediaStorageFailure(error)
        }
    }

    /// Runs `body` in one immediate transaction, rolled back when it fails.
    private func transaction(_ body: () throws(SQLiteFailure) -> Void) throws(MediaStorageFailure) {
        do {
            try connection.execute("BEGIN IMMEDIATE")
        } catch {
            throw MediaStorageFailure(error)
        }
        do {
            try body()
            try connection.execute("COMMIT")
        } catch {
            try? connection.execute("ROLLBACK")
            throw MediaStorageFailure(error)
        }
    }

    /// The tables of ES 1.5.3.
    private static let schema = """
        CREATE TABLE IF NOT EXISTS media_entry (
          key BLOB PRIMARY KEY,
          pool INTEGER NOT NULL,
          bytes INTEGER NOT NULL,
          content INTEGER NOT NULL,
          access_seq INTEGER NOT NULL
        ) STRICT, WITHOUT ROWID;
        CREATE INDEX IF NOT EXISTS media_lru ON media_entry (pool, access_seq);
        CREATE TABLE IF NOT EXISTS media_meta (
          id INTEGER PRIMARY KEY CHECK (id = 1),
          next_seq INTEGER NOT NULL
        ) STRICT;
        INSERT OR IGNORE INTO media_meta (id, next_seq) VALUES (1, 1);
        """
}

/// One row of the index.
struct IndexedEntry: Sendable, Equatable {
    /// The resource's digest.
    let key: MediaKeyDigest
    /// Its pool.
    let pool: CachePool
    /// The file's size.
    let bytes: Int64
    /// What the file holds.
    let content: CachedContent
}

extension MediaStorageFailure {
    /// The class of a SQLite failure: a full disk, or another storage failure.
    init(_ failure: SQLiteFailure) {
        switch failure.code {
        case .full: self = .full
        default: self = .io
        }
    }
}

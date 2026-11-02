import CryptoKit
import FabricCore
import FabricRuntime
import FabricSQLite
import FabricStore
import Foundation

@testable import FabricUI

/// The `ui.sqlite` module of ES 1.8.14, as the composer's store creates it, for tests that need the file's real shape.
enum UIStateModule: SchemaModule {
    /// `ui`.
    static let id = SchemaModuleID("ui")
    /// Version 1.
    static let currentVersion = SchemaVersion.first
    /// Every build reads it.
    static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes it.
    static let minWriterBuild = BuildFloor.anyBuild
    /// The three tables of ES 1.8.14.
    static let creation: [StaticString] = [
        """
        CREATE TABLE draft (
          account     BLOB    NOT NULL,
          room_id     TEXT    NOT NULL,
          thread      TEXT    NOT NULL,
          document    BLOB    NOT NULL,
          PRIMARY KEY (account, room_id, thread)
        ) STRICT, WITHOUT ROWID
        """,
        """
        CREATE TABLE scroll_anchor (
          account    BLOB    NOT NULL,
          room_id    TEXT    NOT NULL,
          anchor     INTEGER NOT NULL,
          item_id    TEXT,
          offset_pt  REAL,
          PRIMARY KEY (account, room_id),
          CHECK ((anchor = 1) = (item_id IS NULL)),
          CHECK ((item_id IS NULL) = (offset_pt IS NULL))
        ) STRICT, WITHOUT ROWID
        """,
        """
        CREATE TABLE selection (
          id       INTEGER PRIMARY KEY CHECK (id = 1),
          account  BLOB    NOT NULL,
          room_id  TEXT    NOT NULL
        ) STRICT
        """,
    ]
    /// No steps yet.
    static let steps: [MigrationStep] = []
}

/// A draft row as a test writes it.
struct DraftRow {
    /// The `account` column.
    let account: [UInt8]
    /// The `room_id` column.
    let room: String
    /// The `thread` column.
    let thread: String
    /// The sealed `document` column.
    let document: [UInt8]
}

/// Files of the UI state tests: real SQLite files in the scratch folder, damaged byte by byte.
///
/// Every function runs on the global executor (`@concurrent`), never on the caller's actor: a UI test calls them from
/// the main actor, which every other UI test of the process shares, and file I/O there would hold all of them up.
enum UIStateFiles {
    /// The page size of the files made here.
    static let pageSize = 4096

    /// Creates a database at `url` in the rollback-journal mode, so every committed byte is in the one file the
    /// test damages, runs `statements` in one transaction, and closes it.
    ///
    /// A fixture's durability does not matter, so nothing is synced (`synchronous = OFF`) and the statements commit
    /// once: the b-tree's shape and page numbers depend on the order of the inserts, not on where commits fall, so the
    /// pages a test damages are the same as with one commit per statement.
    @concurrent
    static func create(at url: URL, statements: [String]) async throws {
        let connection = try SQLiteConnection(path: url.path(percentEncoded: false), mode: .createIfMissing)
        defer { connection.close() }
        try connection.execute("PRAGMA page_size = \(pageSize)")
        try connection.execute("PRAGMA journal_mode = DELETE")
        try connection.execute("PRAGMA synchronous = OFF")
        try connection.execute("BEGIN")
        for statement in statements {
            try connection.execute(statement)
        }
        try connection.execute("COMMIT")
    }

    /// Creates a `ui.sqlite` of the ES 1.8.14 shape holding `drafts`.
    @concurrent
    static func createUIState(at url: URL, drafts: [DraftRow]) async throws {
        var statements = UIStateModule.creation.map { "\($0)" }
        for row in drafts {
            statements.append(
                "INSERT INTO draft (account, room_id, thread, document) VALUES (X'\(hex(row.account))', '\(row.room)', '\(row.thread)', X'\(hex(row.document))')")
        }
        try await create(at: url, statements: statements)
    }

    /// Creates a `registry.sqlite` stand-in whose preference row says background delivery is off.
    ///
    /// Weaker oracle: PN's `device_preference` module of `registry.sqlite` is the registrar's (W11.1) and does not
    /// exist yet, so this is a table of the same shape in a file of the same name.
    @concurrent
    static func createRegistry(at url: URL, backgroundDelivery: BackgroundDeliveryPreference) async throws {
        try await create(
            at: url,
            statements: [
                "CREATE TABLE device_preference (id INTEGER PRIMARY KEY CHECK (id = 1), background_delivery INTEGER NOT NULL) STRICT",
                "INSERT INTO device_preference (id, background_delivery) VALUES (1, \(backgroundDelivery.rawValue))",
            ])
    }

    /// The stored background-delivery preference.
    @concurrent
    static func backgroundDelivery(at url: URL) async throws -> BackgroundDeliveryPreference? {
        let connection = try SQLiteConnection(path: url.path(percentEncoded: false), mode: .readOnly)
        defer { connection.close() }
        let statement = try connection.prepared("SELECT background_delivery FROM device_preference WHERE id = 1")
        guard case .row = try statement.step(), case .integer(let value) = statement.column(at: 0) else {
            return nil
        }
        return BackgroundDeliveryPreference(rawValue: value)
    }

    /// Overwrites the bytes at `offset` in the file with `0xFF`.
    @concurrent
    static func flip(_ url: URL, at offsets: [Int]) async throws {
        var bytes = [UInt8](try Data(contentsOf: url))
        for offset in offsets {
            bytes[offset] = 0xFF
        }
        try Data(bytes).write(to: url)
    }

    /// Damages the page `number` (1-based) so the b-tree page it holds is invalid.
    @concurrent
    static func damagePage(_ number: Int, of url: URL) async throws {
        try await flip(url, at: [(number - 1) * pageSize])
    }

    /// The right-most child of the interior page `number` of a WITHOUT ROWID table (an index b-tree).
    @concurrent
    static func rightmostChild(ofInteriorPage number: Int, in url: URL) async throws -> Int {
        let bytes = [UInt8](try Data(contentsOf: url))
        let header = (number - 1) * pageSize
        precondition(bytes[header] == 0x02, "page \(number) is not an interior index page")
        return (Int(bytes[header + 8]) << 24) | (Int(bytes[header + 9]) << 16) | (Int(bytes[header + 10]) << 8) | Int(bytes[header + 11])
    }

    /// The SHA-256 of the file, as hex.
    @concurrent
    static func digest(of url: URL) async throws -> String {
        hex(Array(SHA256.hash(data: try Data(contentsOf: url))))
    }

    /// Lower-case hex of `bytes`.
    static func hex(_ bytes: [UInt8]) -> String {
        bytes.map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
    }
}

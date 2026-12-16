import FabricSearch
import FabricCore
import FabricSQLite
import FabricStore
import Foundation
import Testing

/// Damage to a closed store's FTS5 tables, written through SQL.
///
/// A raw `SQLiteConnection` with `SQLITE_DBCONFIG_DEFENSIVE` turned off (store connections keep it on) may write FTS5's
/// shadow `_data` table: the surgery reads one block, inverts some of its bytes and writes it back with an
/// `UPDATE`. FTS5 then reads exactly the damaged bytes a flipped byte in the file would give it, so the next statement
/// that reads the block fails with `SQLITE_CORRUPT_VTAB`, without a checkpoint, a copy of the file or a search of it.
enum StoreSurgery {
    /// Flips one byte of `table`'s FTS5 structure record (row 10 of its `_data` table), so the next statement that
    /// writes `table` fails with `SQLITE_CORRUPT_VTAB`.
    static func flipStructureByte(root: URL, of table: FullTextTable = .messages) async throws {
        try flip(.structure, of: table, root: root)
    }

    /// Inverts the four header bytes of `table`'s first leaf page (the lowest `_data` row of a segment leaf), so a
    /// query whose terms that leaf holds fails with `SQLITE_CORRUPT_VTAB` while writes, which only append segments,
    /// still succeed.
    static func corruptFirstLeafHeader(root: URL, of table: FullTextTable) async throws {
        try flip(.firstLeaf, of: table, root: root)
    }

    /// Inverts `block`'s damaged bytes of `table` in the closed store under `root`, in one autocommit `UPDATE`.
    private static func flip(_ block: DataBlock, of table: FullTextTable, root: URL) throws {
        let location = StoreLocation(root: FabricPaths(root: root), account: try AccountKey("0123456789abcdef0123456789abcdef"))
        let connection = try SQLiteConnection(path: location.paths.store.path(percentEncoded: false), mode: .existingOnly)
        defer { connection.close() }
        _ = try connection.configure(.defensive, .off)
        let select = try connection.prepareUncached(block.selection(of: table))
        guard try select.step() == .row, case .integer(let id) = select.column(at: 0), case .blob(var bytes) = select.column(at: 1),
            let last = block.damagedOffsets.last, last < bytes.count
        else {
            throw StoreSurgeryError.blockNotFound
        }
        try select.reset()
        for offset in block.damagedOffsets {
            bytes[offset] ^= 0xFF
        }
        let update = try connection.prepareUncached("UPDATE \(table.testDescription)_data SET block = ?1 WHERE id = ?2")
        try update.bind(.blob(bytes), at: 1)
        try update.bind(.integer(id), at: 2)
        _ = try update.step()
        guard try connection.changes() == 1 else {
            throw StoreSurgeryError.blockNotFound
        }
    }

    /// Turns the closed store's `search` module back into version 1, as a build of that version left it: drops
    /// `search_doc.kind` (the one column version 2 adds) and records version 1 in the catalog, so the next owner runs
    /// the version 1 to 2 step on documents that carry no kind.
    static func downgradeSearchToVersionOne(_ location: StoreLocation) throws {
        let connection = try SQLiteConnection(path: location.paths.store.path(percentEncoded: false), mode: .existingOnly)
        defer { connection.close() }
        // A version 1 build never made version 3's tables (their indexes go with them).
        for table in SearchModule.versionThreeTables {
            try connection.execute("DROP TABLE IF EXISTS \(table)")
        }
        try connection.execute("ALTER TABLE search_doc DROP COLUMN kind")
        try connection.execute("UPDATE schema_module SET version = 1 WHERE module = 'search'")
        try connection.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    }
}

/// A row of an FTS5 table's `_data` table that the surgery damages.
enum DataBlock: Sendable {
    /// The structure record, row 10.
    case structure
    /// The leaf with the lowest row ID (segment ID shifted left by 37 bits, plus the page number).
    case firstLeaf

    /// The offsets inverted: one byte inside the structure record's segment list, or the leaf header's first-rowid
    /// and page-footer offsets.
    var damagedOffsets: [Int] {
        switch self {
        case .structure: [5]
        case .firstLeaf: [0, 1, 2, 3]
        }
    }

    /// The query of this block's row ID and bytes in `table`'s `_data` table; leaf rows have IDs of at least 2^37.
    func selection(of table: FullTextTable) -> String {
        switch self {
        case .structure: "SELECT id, block FROM \(table.testDescription)_data WHERE id = 10"
        case .firstLeaf: "SELECT id, block FROM \(table.testDescription)_data WHERE id >= 137438953472 ORDER BY id LIMIT 1"
        }
    }
}

/// An FTS5 table of the search module.
enum FullTextTable: Sendable, CaseIterable, CustomTestStringConvertible {
    /// `search_fts`.
    case messages
    /// `room_directory_tri`.
    case roomTrigram
    /// `room_directory_word`.
    case roomWord
    /// `people_tri`.
    case peopleTrigram
    /// `people_word`.
    case peopleWord

    /// The four directory tables.
    static let directories: [FullTextTable] = [.roomTrigram, .roomWord, .peopleTrigram, .peopleWord]

    /// The table's name.
    var testDescription: String {
        switch self {
        case .messages: "search_fts"
        case .roomTrigram: "room_directory_tri"
        case .roomWord: "room_directory_word"
        case .peopleTrigram: "people_tri"
        case .peopleWord: "people_word"
        }
    }
}

/// Why the surgery could not run.
enum StoreSurgeryError: Error {
    /// The block to damage is not in the table, or is shorter than the bytes to invert.
    case blockNotFound
}

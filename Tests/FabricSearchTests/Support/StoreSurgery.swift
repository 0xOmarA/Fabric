import FabricCore
import FabricSQLite
import FabricStore
import Foundation
import Testing

/// Byte surgery on a closed store file.
enum StoreSurgery {
    /// Checkpoints the WAL into the file, then flips one byte of `table`'s FTS5 structure record (row 10 of its
    /// `_data` table) where it lies in the file, so the next statement that writes `table` fails with
    /// `SQLITE_CORRUPT_VTAB`. The record is looked for in the whole file, and when it occurs more than once (the
    /// directory tables receive the same writes, so their records can be equal) in the `_data` table's root page.
    static func flipStructureByte(root: URL, of table: FullTextTable = .messages) async throws {
        try await flip(.structure, of: table, root: root)
    }

    /// Checkpoints the WAL into the file, then inverts the four header bytes of `table`'s first leaf page (the
    /// lowest `_data` row of a segment leaf), found like the structure record, so a query whose terms that leaf
    /// holds fails with `SQLITE_CORRUPT_VTAB` while writes, which only append segments, still succeed.
    static func corruptFirstLeafHeader(root: URL, of table: FullTextTable) async throws {
        try await flip(.firstLeaf, of: table, root: root)
    }

    /// Inverts `block`'s damaged bytes in the closed store file.
    private static func flip(_ block: DataBlock, of table: FullTextTable, root: URL) async throws {
        let location = StoreLocation(root: FabricPaths(root: root), account: try AccountKey("0123456789abcdef0123456789abcdef"))
        let readers = try ReaderPool(store: location, connections: ReaderCount(1), profile: .host, sealing: FixedKeys())
        let layout = try await readers.read { snapshot throws(StoreFailure) in
            StructureLayout(
                record: try snapshot.query(DataBlockQuery.block(block, table), NoBindings()).first ?? [],
                rootPage: try snapshot.query(DataRootPageQuery.rootPage(table), NoBindings()).first ?? 0,
                pageSize: try snapshot.query(PageSizeQuery.pageSize, NoBindings()).first ?? 0)
        }.value
        _ = try await WALCheckpointer(store: location, profile: .host).truncate()
        let file = location.paths.store
        var bytes = [UInt8](try Data(contentsOf: file))
        guard let position = layout.position(in: bytes) else {
            throw StoreSurgeryError.structureNotFound
        }
        for offset in block.damagedOffsets {
            bytes[position + offset] ^= 0xFF
        }
        try Data(bytes).write(to: file)
    }

    /// Turns the closed store's `search` module back into version 1, as a build of that version left it: drops
    /// `search_doc.kind` (the one column version 2 adds) and records version 1 in the catalog, so the next owner runs
    /// the version 1 to 2 step on documents that carry no kind.
    static func downgradeSearchToVersionOne(_ location: StoreLocation) throws {
        let connection = try SQLiteConnection(path: location.paths.store.path(percentEncoded: false), mode: .existingOnly)
        defer { connection.close() }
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

/// Where a `_data` row lies.
private struct StructureLayout {
    /// The record's bytes.
    let record: [UInt8]
    /// The `_data` table's root page number.
    let rootPage: Int64
    /// The database page size.
    let pageSize: Int64

    /// The record's offset in `bytes`: its only occurrence in the file, else its only one in the root page.
    func position(in bytes: [UInt8]) -> Int? {
        guard record.count > 6 else {
            return nil
        }
        let everywhere = bytes.ranges(of: record).map(\.lowerBound)
        if everywhere.count == 1 {
            return everywhere.first
        }
        let start = Int((rootPage - 1) * pageSize)
        let end = Int(rootPage * pageSize)
        guard rootPage > 0, pageSize > 0, end <= bytes.count else {
            return nil
        }
        let inRoot = everywhere.filter { $0 >= start && $0 + record.count <= end }
        return inRoot.count == 1 ? inRoot.first : nil
    }
}

/// Why the surgery could not run.
enum StoreSurgeryError: Error {
    /// The damaged row is not found exactly once in the file or in its root page.
    case structureNotFound
}

/// Reads one `_data` row of an FTS5 table.
enum DataBlockQuery: StoreQuery {
    /// The row `DataBlock` names, of the table.
    case block(DataBlock, FullTextTable)
    /// No parameters.
    typealias Bindings = NoBindings
    /// The block.
    typealias Row = [UInt8]
    /// The SQL; leaf rows have IDs of at least 2^37.
    var sql: StaticString {
        switch self {
        case .block(.structure, .messages): "SELECT block FROM search_fts_data WHERE id = 10"
        case .block(.structure, .roomTrigram): "SELECT block FROM room_directory_tri_data WHERE id = 10"
        case .block(.structure, .roomWord): "SELECT block FROM room_directory_word_data WHERE id = 10"
        case .block(.structure, .peopleTrigram): "SELECT block FROM people_tri_data WHERE id = 10"
        case .block(.structure, .peopleWord): "SELECT block FROM people_word_data WHERE id = 10"
        case .block(.firstLeaf, .messages): "SELECT block FROM search_fts_data WHERE id >= 137438953472 ORDER BY id LIMIT 1"
        case .block(.firstLeaf, .roomTrigram): "SELECT block FROM room_directory_tri_data WHERE id >= 137438953472 ORDER BY id LIMIT 1"
        case .block(.firstLeaf, .roomWord): "SELECT block FROM room_directory_word_data WHERE id >= 137438953472 ORDER BY id LIMIT 1"
        case .block(.firstLeaf, .peopleTrigram): "SELECT block FROM people_tri_data WHERE id >= 137438953472 ORDER BY id LIMIT 1"
        case .block(.firstLeaf, .peopleWord): "SELECT block FROM people_word_data WHERE id >= 137438953472 ORDER BY id LIMIT 1"
        }
    }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// Reads the root page of an FTS5 table's `_data` table.
enum DataRootPageQuery: StoreQuery {
    /// From the schema table.
    case rootPage(FullTextTable)
    /// No parameters.
    typealias Bindings = NoBindings
    /// The page number.
    typealias Row = Int64
    /// The SQL.
    var sql: StaticString {
        switch self {
        case .rootPage(.messages): "SELECT rootpage FROM sqlite_schema WHERE name = 'search_fts_data'"
        case .rootPage(.roomTrigram): "SELECT rootpage FROM sqlite_schema WHERE name = 'room_directory_tri_data'"
        case .rootPage(.roomWord): "SELECT rootpage FROM sqlite_schema WHERE name = 'room_directory_word_data'"
        case .rootPage(.peopleTrigram): "SELECT rootpage FROM sqlite_schema WHERE name = 'people_tri_data'"
        case .rootPage(.peopleWord): "SELECT rootpage FROM sqlite_schema WHERE name = 'people_word_data'"
        }
    }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// Reads the database page size.
enum PageSizeQuery: StoreQuery {
    /// The pragma.
    case pageSize
    /// No parameters.
    typealias Bindings = NoBindings
    /// The size in bytes.
    typealias Row = Int64
    /// The SQL.
    var sql: StaticString { "SELECT page_size FROM pragma_page_size" }
    /// `search`.
    var module: SchemaModuleID { .search }
}

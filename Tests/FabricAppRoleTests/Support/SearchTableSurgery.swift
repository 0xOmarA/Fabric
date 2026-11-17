import FabricCore
import FabricSQLite
import FabricSearch
import FabricStore
import Foundation

/// Byte surgery on a scene account's closed store, so the launched app meets FTS5 damage that only queries see (DC 14.8):
/// the four header bytes of a search table's first leaf (its lowest `_data` row of a segment leaf) are inverted where
/// the leaf lies in the file, so a query whose terms that leaf holds fails with `SQLITE_CORRUPT_VTAB`, while writes,
/// which only append segments, still commit and request nothing.
///
/// The app-role counterpart of FabricSearchTests' `StoreSurgery`, over the scene's sealing key and account rather than
/// the search suite's fixed ones (test targets share no support code).
///
/// ```swift
/// try await SearchTableSurgery.corruptFirstLeaf(of: .peopleWord, account: account.key, in: scene)
/// ```
enum SearchTableSurgery {
    /// Checkpoints the WAL of `account`'s store into its file, then inverts the header bytes of `table`'s first leaf;
    /// no process may have the store open.
    @MainActor
    static func corruptFirstLeaf(of table: SearchTable, account: AccountKey, in scene: AppScene) async throws {
        let location = StoreLocation(root: scene.paths, account: account)
        let readers = try scene.readers(of: account)
        let layout = try await readers.read { snapshot throws(StoreFailure) in
            LeafLayout(
                block: try snapshot.query(FirstLeafQuery.of(table), NoBindings()).first ?? [],
                rootPage: try snapshot.query(LeafRootPageQuery.of(table), NoBindings()).first ?? 0,
                pageSize: try snapshot.query(LeafPageSizeQuery.pageSize, NoBindings()).first ?? 0)
        }.value
        let file = location.paths.store
        // No process owns the closed store, so the surgery checkpoints it on a connection of its own: the store's
        // checkpointers write only under an owner's lease.
        let surgeon = try SQLiteConnection(path: file.path(percentEncoded: false), mode: .existingOnly)
        try surgeon.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        surgeon.close()
        var bytes = [UInt8](try Data(contentsOf: file))
        guard let position = layout.position(in: bytes) else {
            throw SearchTableSurgeryError.leafNotFound(table, length: layout.block.count, occurrences: bytes.ranges(of: layout.block).count, rootPage: layout.rootPage)
        }
        for offset in 0..<4 {
            bytes[position + offset] ^= 0xFF
        }
        try Data(bytes).write(to: file)
    }
}

/// The FTS5 tables the surgery damages: the two people search reads (the word table for any query of an alphabet, the
/// trigram table for three or more characters of a script without spaces, DC 14.6), and the message index.
enum SearchTable: Sendable, Equatable {
    /// `people_tri`.
    case peopleTrigram
    /// `people_word`.
    case peopleWord
    /// `search_fts`.
    case messages
}

/// Why the surgery could not run.
enum SearchTableSurgeryError: Error {
    /// The table's first leaf is not found exactly once in the file or in its `_data` table's root page.
    case leafNotFound(SearchTable, length: Int, occurrences: Int, rootPage: Int64)
}

/// Where the first leaf lies.
private struct LeafLayout {
    /// The leaf's bytes.
    let block: [UInt8]
    /// The `_data` table's root page number.
    let rootPage: Int64
    /// The database page size.
    let pageSize: Int64

    /// The leaf's offset in `bytes`: its only occurrence in the file, else its only one in the root page.
    func position(in bytes: [UInt8]) -> Int? {
        guard block.count > 6 else {
            return nil
        }
        let everywhere = bytes.ranges(of: block).map(\.lowerBound)
        if everywhere.count == 1 {
            return everywhere.first
        }
        let start = Int((rootPage - 1) * pageSize)
        let end = Int(rootPage * pageSize)
        guard rootPage > 0, pageSize > 0, end <= bytes.count else {
            return nil
        }
        let inRoot = everywhere.filter { $0 >= start && $0 + block.count <= end }
        return inRoot.count == 1 ? inRoot.first : nil
    }
}

/// Reads a table's first leaf: the lowest `_data` row ID of a segment leaf (at least 2^37).
private enum FirstLeafQuery: StoreQuery {
    /// Of this table.
    case of(SearchTable)
    /// No parameters.
    typealias Bindings = NoBindings
    /// The leaf.
    typealias Row = [UInt8]
    /// The SQL.
    var sql: StaticString {
        switch self {
        case .of(.peopleTrigram): "SELECT block FROM people_tri_data WHERE id >= 137438953472 ORDER BY id LIMIT 1"
        case .of(.peopleWord): "SELECT block FROM people_word_data WHERE id >= 137438953472 ORDER BY id LIMIT 1"
        case .of(.messages): "SELECT block FROM search_fts_data WHERE id >= 137438953472 ORDER BY id LIMIT 1"
        }
    }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// Reads the root page of a table's `_data` table.
private enum LeafRootPageQuery: StoreQuery {
    /// Of this table.
    case of(SearchTable)
    /// No parameters.
    typealias Bindings = NoBindings
    /// The page number.
    typealias Row = Int64
    /// The SQL.
    var sql: StaticString {
        switch self {
        case .of(.peopleTrigram): "SELECT rootpage FROM sqlite_schema WHERE name = 'people_tri_data'"
        case .of(.peopleWord): "SELECT rootpage FROM sqlite_schema WHERE name = 'people_word_data'"
        case .of(.messages): "SELECT rootpage FROM sqlite_schema WHERE name = 'search_fts_data'"
        }
    }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// Reads the database page size.
private enum LeafPageSizeQuery: StoreQuery {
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

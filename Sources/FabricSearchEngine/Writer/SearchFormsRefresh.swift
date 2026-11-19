internal import FabricCore
package import FabricStore

/// The stored forms' rebuild (search engine options 4.6, step 5): the system tagger's word forms depend on the macOS
/// build, and Fabric's analysis rules on its own revision, so when either differs from what the file's tokens were cut
/// with, every record's tokens are cut again in the background, newest first, a chunk per search-file transaction.
///
/// The marker is `search_meta`: `formsBuild` and `analyzer` name what the stored tokens were cut with and change only
/// when the last chunk is written; `formsCursor` holds the key below which records are still to do, written in the same
/// transaction as each chunk, so a refresh cut short resumes where it stopped. Records the live path or the batch path
/// write meanwhile are cut with the running analyser already; cutting them again changes nothing. The whole file's
/// rebuild is `search-move`'s.
package enum SearchFormsState: Sendable, Equatable {
    /// The stored tokens are the running analyser's.
    case current
    /// Records with keys below `below` are still to cut again (`Int64.max` before the first chunk).
    case owed(below: Int64)
}

/// `search_meta`'s values for the forms' rebuild.
enum SearchFormsMeta {
    /// The cursor's key, beside `SearchMetaKey`'s.
    static let cursorKey = "formsCursor"

    /// The state `txn` holds for `revision`.
    static func state<Transaction: SearchFileTransaction & ~Copyable>(
        for revision: AnalyzerRevision, in txn: borrowing Transaction
    ) throws(StoreFailure) -> SearchFormsState {
        if let cursor = try txn.query(SearchMetaIntegerQuery.value, cursorKey).first {
            return .owed(below: cursor)
        }
        let build = try txn.query(SearchMetaQuery.value, SearchMetaKey.formsBuild.rawValue).first
        let analyzer = try txn.query(SearchMetaIntegerQuery.value, SearchMetaKey.analyzer.rawValue).first
        guard build == Array(revision.systemBuild.utf8), analyzer == revision.fabric else {
            return .owed(below: Int64.max)
        }
        return .current
    }

    /// Records `revision` as the stored tokens' and clears the cursor.
    static func finish<Transaction: SearchFileTransaction & ~Copyable>(
        _ revision: AnalyzerRevision, in txn: inout Transaction
    ) throws(StoreFailure) {
        try txn.execute(SearchMetaStatement.set, .value(.formsBuild, Array(revision.systemBuild.utf8)))
        try txn.execute(SearchMetaStatement.set, .integer(.analyzer, revision.fabric))
        try txn.execute(SearchMetaDelete.byKey, cursorKey)
    }

    /// Moves the cursor below `key`.
    static func advance<Transaction: SearchFileTransaction & ~Copyable>(
        below key: Int64, in txn: inout Transaction
    ) throws(StoreFailure) {
        try txn.execute(SearchMetaRawSet.set, Parameters(cursorKey, key))
    }
}

/// Deletes one `search_meta` key.
enum SearchMetaDelete: StoreStatement {
    /// By key.
    case byKey

    /// The key.
    typealias Bindings = String

    /// The SQL.
    var sql: StaticString { "DELETE FROM search_meta WHERE key = ?" }
    /// The search file.
    var module: SchemaModuleID { .searchFile }
}

/// Sets a `search_meta` key the writer owns beside `SearchMetaKey`'s.
enum SearchMetaRawSet: StoreStatement {
    /// The upsert.
    case set

    /// The key and the value.
    typealias Bindings = Parameters<String, Int64>

    /// The SQL.
    var sql: StaticString { "INSERT INTO search_meta (key, value) VALUES (?, ?) ON CONFLICT (key) DO UPDATE SET value = excluded.value" }
    /// The search file.
    var module: SchemaModuleID { .searchFile }
}

extension SearchFileWriter {
    /// Cuts `record`'s row again with `tokens` and records the running analysis, keeping everything else.
    func reanalyse<Transaction: SearchFileTransaction & ~Copyable>(
        _ record: SearchRecord, tokens: [IndexToken], in txn: inout Transaction
    ) throws(StoreFailure) {
        try txn.execute(TextIndexWrite.delete, .key(record.key))
        try txn.execute(TextIndexWrite.insert, try Self.row(record.key, tokens: tokens, record: record, encoding: encoding))
        try txn.execute(RecordWrite.kinds, .kinds(record.kinds, key: record.key))
        try txn.execute(RecordWrite.analysis, .analysis(analyzer.revision.fabric, key: record.key))
    }
}

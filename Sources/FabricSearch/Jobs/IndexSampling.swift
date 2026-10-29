internal import FabricCore
internal import FabricStore

/// The sampled verification of DC 14.8: a random document's sealed text, re-tokenised, must be found again by a
/// MATCH on its room token and one of its text tokens.
///
/// A flipped byte in FTS5's shadow pages either makes the MATCH fail with `SQLITE_CORRUPT_VTAB` (D15), which the
/// caller treats as damage, or makes it miss the document; a sealed text that no longer opens is `corruptRow`,
/// which fails the chunk like any store failure.
struct IndexSampling {
    /// The source of sample positions.
    let sampler: any VerificationSampler

    /// Whether `count` sampled documents all match; true for an empty index.
    func verify(count: Int, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        guard count > 0, let range = try snapshot.query(KeyRangeQuery.all, NoBindings()).first?.range else {
            return true
        }
        let blind = BlindTokenizer(key: try snapshot.derivedKey(.searchIndex))
        for _ in 0..<count {
            guard let document = try snapshot.query(DocumentAtOrAboveQuery.position, sampler.position(in: range)).first else {
                continue
            }
            guard try verify(document, blind: blind, in: snapshot) else {
                return false
            }
        }
        return true
    }

    /// Whether one document's tokens find it.
    private func verify(_ document: StoredDocument, blind: BlindTokenizer, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> Bool
    {
        let text = try snapshot.unseal(document.text, column: SearchDocText.column, rowKey: SearchDocText.rowKey(document.event))
        guard !text.isEmpty else {
            return true
        }
        guard case .interned(let room) = try snapshot.identifier(of: document.room) else {
            return false
        }
        let normalized = SearchNormalizer.normalize(String(decoding: text, as: UTF8.self))
        guard let token = blind.hash(Array(SearchTokenizer.documentTokens(of: normalized))).min() else {
            return true
        }
        let match = "\(token.quoted) AND \(blind.roomToken(room).quoted)"
        return try !snapshot.query(SampleMatchQuery.byKey, Parameters(match, document.key.rawValue)).isEmpty
    }
}

/// The smallest and largest document key.
struct KeyRange: SQLRowDecodable, Sendable {
    /// Both ends, when the index holds any document.
    let range: ClosedRange<Int64>?

    /// Decodes `min(doc_id), max(doc_id)`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        guard let low = try row.optionalInt64(0), let high = try row.optionalInt64(1), low <= high else {
            range = nil
            return
        }
        range = low...high
    }
}

/// Reads the key range of `search_doc`.
enum KeyRangeQuery: StoreQuery {
    /// Every document.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The range.
    typealias Row = KeyRange

    /// The SQL; both ends come from the primary key.
    var sql: StaticString { "SELECT min(doc_id), max(doc_id) FROM search_doc" }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// Reads the first document at or above a key.
enum DocumentAtOrAboveQuery: StoreQuery {
    /// From a position.
    case position

    /// The position.
    typealias Bindings = Int64
    /// The row.
    typealias Row = StoredDocument

    /// The SQL.
    var sql: StaticString {
        "SELECT doc_id, event_nid, room_nid, content_version, text, kind FROM search_doc WHERE doc_id >= ? ORDER BY doc_id LIMIT 1"
    }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// Checks that a MATCH returns one document.
enum SampleMatchQuery: StoreQuery {
    /// By key.
    case byKey

    /// The MATCH expression and the key.
    typealias Bindings = Parameters<String, Int64>
    /// The rowid, when found.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT rowid FROM search_fts WHERE search_fts MATCH ? AND rowid = ?" }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// The search file's word list for typing corrections (`docs/research/search-spelling-help.md` SP2, SP3), read on a
/// connection that attached the file for reading (the owner's search readers, `SearchFileHandle.File.readers`), where
/// `temp.search_vocab` exists (`SearchFileAttachment.vocabularyCreation`).
///
/// A word is an unprefixed term of `search_text` column `t`: every other mark the analyser stores starts with a control
/// scalar (U+0001 to U+0006), so `term >= ' '` keeps the words and nothing else. Field tokens live in column `f`.
///
/// ```swift
/// let words = try SearchFileWords.read(minLength: 3, maxLength: 32, limit: 300_000, in: snapshot)
/// let stamp = try SearchFileWords.appliedCommit(in: snapshot)   // rebuild the lexicon when it moved
/// ```
package enum SearchFileWords {
    /// The words of `minLength` to `maxLength` characters, each with the number of messages holding it, the most held
    /// first (then by the word), at most `limit` of them.
    package static func read(minLength: Int, maxLength: Int, limit: Int, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> [SearchFileWord]
    {
        try snapshot.query(SearchVocabularyQuery.words, Parameters(Int64(minLength), Int64(maxLength), Int64(limit))).map {
            SearchFileWord(word: $0.term, messages: Int(clamping: $0.documents))
        }
    }

    /// The file's `appliedCommit` (`search_meta`), which moves with every commit the writer drains into the file; nil in
    /// a file nothing was written to yet.
    package static func appliedCommit(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Int64? {
        try snapshot.query(SearchAppliedCommitQuery.value, NoBindings()).first
    }
}

/// One word of the search file's index and the number of messages that hold it.
package struct SearchFileWord: Sendable, Hashable {
    /// The word, case and accents folded as the analyser stores it.
    package let word: String
    /// The messages holding it (FTS5's document count for the term in column `t`).
    package let messages: Int

    /// A word from its parts.
    package init(word: String, messages: Int) {
        self.word = word
        self.messages = messages
    }
}

/// One row of the vocabulary.
struct SearchVocabularyRow: SQLRowDecodable, Sendable {
    /// The term.
    let term: String
    /// Its documents in column `t`.
    let documents: Int64

    /// Decodes `term, doc`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        term = try row.text(0)
        documents = try row.int64(1)
    }
}

/// The vocabulary's word list.
enum SearchVocabularyQuery: StoreQuery {
    /// The words of column `t` by length, the most held first.
    case words

    /// The shortest and longest length in characters, and the most words.
    typealias Bindings = Parameters<Int64, Int64, Int64>
    /// A term and its documents.
    typealias Row = SearchVocabularyRow

    /// The SQL: the term list of `fts5vocab`, which reads the index and stores nothing.
    var sql: StaticString {
        """
        SELECT term, doc FROM temp.search_vocab
        WHERE col = 't' AND term >= ' ' AND length(term) BETWEEN ?1 AND ?2
        ORDER BY doc DESC, term LIMIT ?3
        """
    }
    /// The search file's module.
    var module: SchemaModuleID { .searchFile }
}

/// The search file's `appliedCommit`.
enum SearchAppliedCommitQuery: StoreQuery {
    /// The value.
    case value

    /// No parameters.
    typealias Bindings = NoBindings
    /// The commit.
    typealias Row = Int64

    /// The SQL; a seek on the key.
    var sql: StaticString { "SELECT value FROM search.search_meta WHERE key = 'appliedCommit'" }
    /// The search file's module.
    var module: SchemaModuleID { .searchFile }
}

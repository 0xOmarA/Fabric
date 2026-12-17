package import FabricStore

/// The search file is disposable. Every replacement gets a fresh key and must
/// rebuild from the account store, even if a crash leaves the old file in place.
package enum SearchFileGenerations {
    package static func current(in txn: borrowing WriteTransaction) throws(StoreFailure) -> SearchFileIdentity? {
        guard let bytes = try txn.query(SearchGenerationSQL.stateBlob, SearchStateKey.salt.rawValue).first,
            let salt = SearchFileSalt(bytes: bytes)
        else { return nil }
        let number = try txn.query(SearchGenerationSQL.stateInteger, SearchStateKey.generation.rawValue).first ?? 1
        guard let generation = UInt32(exactly: number) else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "a search file generation out of range"))
        }
        return SearchFileIdentity(generation: generation, salt: salt)
    }

    package static func startNew(in txn: inout WriteTransaction) throws(StoreFailure) -> SearchFileIdentity {
        let generation = (try current(in: txn)?.generation ?? 0) &+ 1
        let salt = SearchFileSalt.random()
        for key in [SearchStateKey.moved, .appliedCommit] {
            try txn.execute(searchFileStateDelete, key.rawValue, effect: .bookkeeping)
        }
        try txn.execute(searchFileStateIntegerWrite, Parameters(SearchStateKey.generation.rawValue, Int64(generation)), effect: .bookkeeping)
        try txn.execute(SearchGenerationSQL.writeBlob, Parameters(SearchStateKey.salt.rawValue, salt.bytes), effect: .bookkeeping)
        return SearchFileIdentity(generation: generation, salt: salt)
    }
}

/// One search file: the key generation and the salt its page key is derived from.
package struct SearchFileIdentity: Sendable, Equatable {
    /// The key generation.
    package let generation: UInt32
    package let salt: SearchFileSalt

    package init(generation: UInt32, salt: SearchFileSalt) {
        self.generation = generation
        self.salt = salt
    }
}

/// Persisted generation state of the search file.
enum SearchGenerationSQL {
    /// One blob value of `search_state`.
    /// Binds the key.
    /// A seek on the primary key.
    static let stateBlob: some StoreQuery<String, [UInt8]> = SearchModule.query(
        "SELECT value FROM search_state WHERE key = ?1 AND typeof(value) = 'blob'"
    )

    /// One integer value of `search_state`.
    /// Binds the key.
    /// A seek on the primary key.
    static let stateInteger: some StoreQuery<String, Int64> = SearchModule.query(
        "SELECT value FROM search_state WHERE key = ?1 AND typeof(value) = 'integer'"
    )

    /// Writes one blob value of `search_state`.
    /// Binds the key and the value.
    static let writeBlob: some StoreStatement<Parameters<String, [UInt8]>> = SearchModule.statement(
        "INSERT OR REPLACE INTO search_state (key, value) VALUES (?1, ?2)"
    )
}

/// Writes one integer value of `search_state`.
/// Binds the key and the value.
private let searchFileStateIntegerWrite: some StoreStatement<Parameters<String, Int64>> = SearchModule.statement(
    "INSERT OR REPLACE INTO search_state (key, value) VALUES (?1, ?2)"
)

/// Deletes one key of `search_state`.
/// Binds the key.
private let searchFileStateDelete: some StoreStatement<String> = SearchModule.statement("DELETE FROM search_state WHERE key = ?1")

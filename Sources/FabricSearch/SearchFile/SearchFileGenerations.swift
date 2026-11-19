package import FabricStore

/// Which search file is the account's, as the account store records it in `search_state` (DC 2.8.3, 2.8.9;
/// search-spec-proposal.md#the-search-engine-contract 2): the current file's key generation and salt, the next file a key change is building, and the
/// one before the last completed key change.
///
/// Two transitions, each one store transaction:
/// - `startNew`: the one way to throw a file away and start a new one (a damaged file, code 8202; a file no
///   candidate key opens; a mismatch of `appliedCommit` at open). A generation past every one recorded and a new
///   salt; the key change's and the move's state is cleared, so the new file is moved again. The caller then deletes
///   the old files (`SearchFileKeyChange.discard`) and creates the new one by attaching it; a crash in between leaves
///   files no recorded key opens, which the next open throws away the same way.
/// - `promote`: a key change's next file became the file (`SearchFileKeyChange.settle` returned it). Its pages are a
///   copy of the old file's, so the move's progress inside it is true, and `moved`, which names the moved file by its
///   salt, follows it when it named the old one; `buildCursor` stays as it is.
///
/// ```swift
/// let fresh = try SearchFileGenerations.startNew(in: &txn)        // then discard the old files and attach
/// try SearchFileGenerations.promote(in: &txn)                     // after settle renamed the next file into place
/// ```
package enum SearchFileGenerations {
    /// The current file's generation and salt; nil when no file was created yet.
    package static func current(in txn: borrowing WriteTransaction) throws(StoreFailure) -> SearchFileIdentity? {
        try identity(generation: .generation, salt: .salt, in: txn)
    }

    /// The file a key change is building, if any.
    package static func pending(in txn: borrowing WriteTransaction) throws(StoreFailure) -> SearchFileIdentity? {
        try identity(generation: .pendingGeneration, salt: .pendingSalt, in: txn)
    }

    /// The file before the last completed key change, if any.
    package static func previous(in txn: borrowing WriteTransaction) throws(StoreFailure) -> SearchFileIdentity? {
        try identity(generation: .previousGeneration, salt: .previousSalt, in: txn)
    }

    /// Records a new file: a generation one past the highest recorded (1 for the first file) and a new salt; clears
    /// the pending and previous files, `moved`, `buildCursor` and `appliedCommit`. Returns the new file's identity.
    package static func startNew(in txn: inout WriteTransaction) throws(StoreFailure) -> SearchFileIdentity {
        let recorded = [try current(in: txn), try pending(in: txn), try previous(in: txn)].compactMap(\.self).map(\.generation)
        let fresh = SearchFileIdentity(generation: (recorded.max() ?? 0) &+ 1, salt: SearchFileSalt.random())
        for key in [SearchStateKey.pendingGeneration, .pendingSalt, .previousGeneration, .previousSalt, .moved, .buildCursor, .appliedCommit] {
            try txn.execute(SearchFileStateDelete.key, key.rawValue, effect: .bookkeeping)
        }
        try write(fresh, generation: .generation, salt: .salt, in: &txn)
        return fresh
    }

    /// Records that the key change's next file became the file: the old file becomes the previous one, the pending
    /// one the current one; `moved` follows when it named the old file. Refused when no key change is pending.
    package static func promote(in txn: inout WriteTransaction) throws(StoreFailure) {
        guard let next = try pending(in: txn), let old = try current(in: txn) else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "no search file key change is pending"))
        }
        let moved = try txn.query(SearchFileStateBlob.value, SearchStateKey.moved.rawValue).first
        try write(old, generation: .previousGeneration, salt: .previousSalt, in: &txn)
        try write(next, generation: .generation, salt: .salt, in: &txn)
        for key in [SearchStateKey.pendingGeneration, .pendingSalt] {
            try txn.execute(SearchFileStateDelete.key, key.rawValue, effect: .bookkeeping)
        }
        if moved == old.salt.bytes {
            try txn.execute(SearchFileStateBlobWrite.value, Parameters(SearchStateKey.moved.rawValue, next.salt.bytes), effect: .bookkeeping)
        }
    }

    /// Records the file a key change starts building (DC 2.8.9 step 2): a generation one past the current one and a
    /// new salt. Returns it.
    package static func beginKeyChange(in txn: inout WriteTransaction) throws(StoreFailure) -> SearchFileIdentity {
        guard let old = try current(in: txn) else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "no search file to change the key of"))
        }
        let next = SearchFileIdentity(generation: old.generation &+ 1, salt: SearchFileSalt.random())
        try write(next, generation: .pendingGeneration, salt: .pendingSalt, in: &txn)
        return next
    }

    /// The identity stored under `generation` and `salt`, if both are.
    private static func identity(generation: SearchStateKey, salt: SearchStateKey, in txn: borrowing WriteTransaction)
        throws(StoreFailure) -> SearchFileIdentity?
    {
        guard let bytes = try txn.query(SearchFileStateBlob.value, salt.rawValue).first, let salt = SearchFileSalt(bytes: bytes) else {
            return nil
        }
        let number = try txn.query(SearchFileStateInteger.value, generation.rawValue).first ?? 1
        guard let generation = UInt32(exactly: number) else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "a search file generation out of range"))
        }
        return SearchFileIdentity(generation: generation, salt: salt)
    }

    /// Writes `identity` under `generation` and `salt`.
    private static func write(_ identity: SearchFileIdentity, generation: SearchStateKey, salt: SearchStateKey, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        try txn.execute(SearchFileStateIntegerWrite.value, Parameters(generation.rawValue, Int64(identity.generation)), effect: .bookkeeping)
        try txn.execute(SearchFileStateBlobWrite.value, Parameters(salt.rawValue, identity.salt.bytes), effect: .bookkeeping)
    }
}

/// One search file: the key generation and the salt its page key is derived from.
package struct SearchFileIdentity: Sendable, Equatable {
    /// The key generation.
    package let generation: UInt32
    /// The salt.
    package let salt: SearchFileSalt

    /// An identity from its parts.
    package init(generation: UInt32, salt: SearchFileSalt) {
        self.generation = generation
        self.salt = salt
    }
}

/// One blob value of `search_state`.
enum SearchFileStateBlob: StoreQuery {
    /// By key.
    case value

    /// The key.
    typealias Bindings = String
    /// The value.
    typealias Row = [UInt8]

    /// The SQL; a seek on the primary key.
    var sql: StaticString { "SELECT value FROM search_state WHERE key = ?1 AND typeof(value) = 'blob'" }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// One integer value of `search_state`.
enum SearchFileStateInteger: StoreQuery {
    /// By key.
    case value

    /// The key.
    typealias Bindings = String
    /// The value.
    typealias Row = Int64

    /// The SQL; a seek on the primary key.
    var sql: StaticString { "SELECT value FROM search_state WHERE key = ?1 AND typeof(value) = 'integer'" }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// Writes one blob value of `search_state`.
enum SearchFileStateBlobWrite: StoreStatement {
    /// By key.
    case value

    /// The key and the value.
    typealias Bindings = Parameters<String, [UInt8]>

    /// The SQL.
    var sql: StaticString { "INSERT OR REPLACE INTO search_state (key, value) VALUES (?1, ?2)" }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// Writes one integer value of `search_state`.
enum SearchFileStateIntegerWrite: StoreStatement {
    /// By key.
    case value

    /// The key and the value.
    typealias Bindings = Parameters<String, Int64>

    /// The SQL.
    var sql: StaticString { "INSERT OR REPLACE INTO search_state (key, value) VALUES (?1, ?2)" }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// Deletes one key of `search_state`.
enum SearchFileStateDelete: StoreStatement {
    /// By key.
    case key

    /// The key.
    typealias Bindings = String

    /// The SQL.
    var sql: StaticString { "DELETE FROM search_state WHERE key = ?1" }
    /// `search`.
    var module: SchemaModuleID { .search }
}

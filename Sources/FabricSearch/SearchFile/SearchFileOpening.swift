package import FabricCore
package import FabricSQLite
package import FabricStore
internal import Foundation
internal import os

/// Opening the account's search file when the account opens (DC 2.8, 3.6; search-spec-proposal.md#the-search-engine-contract 2), before any search
/// answer reads it. Nothing here makes it answer: the switch stays where it is.
///
/// 1. In one store transaction, the file's identity (`SearchFileGenerations`; the first open of an account records a
///    first generation and salt) and the page keys of the current, pending and previous files, derived inside the
///    store so the sealing key never leaves it.
/// 2. `SearchFileKeyChange.settle` picks the file among them; a key change's next file that won is promoted.
/// 3. The file is attached for writing; a missing or empty one is created through the attachment (the module's
///    tables, version 1).
/// 4. A file is thrown away and created again (`SearchFileGenerations.startNew`, then `SearchFileKeyChange.discard`)
///    when no recorded key opens it, its pages fail to authenticate (code 8202), its version is not this build's, or
///    it holds less than the store saw durable: its `appliedCommit` is below the store's `appliedCommit`, which the
///    writer's stage sets to the file's checkpointed commit (a file ahead of it is normal: its newer commits are in
///    its log, and a power cut that loses them is repaired from the outbox, not rebuilt). At most once per open: the
///    new file failing too is thrown.
///
/// ```swift
/// let opened = try await SearchFileOpening.open(paths: paths, state: store, connect: writerConnection)
/// ```
package enum SearchFileOpening {
    /// What opening did.
    package enum Outcome: Sendable, Hashable {
        /// The file was there and is the account's.
        case opened
        /// There was no file; one was created.
        case created
        /// The file was thrown away and a new one created, for this reason.
        case replaced(Reason)
    }

    /// Why a file was thrown away.
    package enum Reason: Sendable, Hashable {
        /// No recorded key opens it.
        case unknownKey
        /// Its pages failed to authenticate (8202), SQLite found it corrupt, or it is not in the sealed layout (a creation
        /// a crash cut short).
        case damaged
        /// Its `user_version` is not this build's.
        case otherVersion(Int64)
        /// Its `appliedCommit` is below the commit the store saw it hold durably.
        case behindTheStore
    }

    /// An opened search file.
    package struct Opened: Sendable {
        /// How connections attach it.
        package let attachment: SearchFileAttachment
        /// Its identity.
        package let identity: SearchFileIdentity
        /// What opening did.
        package let outcome: Outcome
    }

    /// Opens the account's search file under `paths`: `state` writes the store's `search_state`, `connect` opens a
    /// connection with `attachment` attached for writing (created if missing), which this closes; the opening reads
    /// only the attached schema through it.
    package static func open(
        paths: AccountPaths, state: some SearchFileStateWriting,
        connect: @Sendable (SearchFileAttachment) throws(StoreFailure) -> SQLiteConnection
    ) async throws -> Opened {
        let keys = try await state.writeSearchState { txn throws(StoreFailure) in try SearchFileKeys.read(in: &txn) }
        let chosen: SearchFileIdentity?
        switch try SearchFileKeyChange.settle(current: paths.searchFile, next: paths.nextSearchFile, candidates: keys.all.map(\.key)) {
        case .file(let key):
            if let pending = keys.pending, key.generation == pending.identity.generation {
                try await state.writeSearchState { txn throws(StoreFailure) in try SearchFileGenerations.promote(in: &txn) }
                chosen = pending.identity
            } else {
                chosen = keys.all.first { $0.key.generation == key.generation && $0.identity == keys.current.identity }?.identity
            }
        case .undecided:
            chosen = Self.isEmpty(paths.searchFile) ? keys.current.identity : nil
        }
        guard let identity = chosen, let key = keys.all.first(where: { $0.identity == identity })?.key else {
            return try await replace(paths: paths, state: state, connect: connect, because: .unknownKey)
        }
        let created = isEmpty(paths.searchFile)
        switch try check(SearchFileAttachment(file: paths.searchFile, key: key, sealedBefore: 0), storeCommit: keys.appliedCommit, connect: connect) {
        case .success(let sealedWrites):
            let attachment = SearchFileAttachment(file: paths.searchFile, key: key, sealedBefore: sealedWrites)
            return Opened(attachment: attachment, identity: identity, outcome: created ? .created : .opened)
        case .failure(let refusal):
            return try await replace(paths: paths, state: state, connect: connect, because: refusal.reason)
        }
    }

    /// Throws the file away, records a new one and creates it; a failure of the new file is thrown. The opening runs it
    /// on a refusal; the owner's `SearchFileHandle` runs it when the search side meets a damaged page later.
    package static func replace(
        paths: AccountPaths, state: some SearchFileStateWriting,
        connect: @Sendable (SearchFileAttachment) throws(StoreFailure) -> SQLiteConnection, because reason: Reason
    ) async throws -> Opened {
        Log.search.notice("the search file is replaced: \(cases: reason)")
        let fresh = try await state.writeSearchState { txn throws(StoreFailure) in
            let identity = try SearchFileGenerations.startNew(in: &txn)
            return SearchFileKey(identity: identity, key: try SearchFileKeys.key(of: identity, in: txn))
        }
        try SearchFileKeyChange.discard(current: paths.searchFile, next: paths.nextSearchFile)
        let attachment = SearchFileAttachment(file: paths.searchFile, key: fresh.key, sealedBefore: 0)
        if case .failure(let refusal) = try check(attachment, storeCommit: 0, connect: connect) {
            throw SearchFileOpeningError.newFileRefused(refusal.reason)
        }
        return Opened(attachment: attachment, identity: fresh.identity, outcome: .replaced(reason))
    }

    /// Attaches `attachment` once and checks the file's version and applied commit; on success, the sealed writes
    /// its `search_meta` records under its key (DC 2.8.4), which the attachment the connections use starts from.
    private static func check(
        _ attachment: SearchFileAttachment, storeCommit: Int64,
        connect: @Sendable (SearchFileAttachment) throws(StoreFailure) -> SQLiteConnection
    ) throws -> Result<UInt64, SearchFileRefusal> {
        let connection: SQLiteConnection
        do {
            connection = try connect(attachment)
        } catch .io(code: 8202), .corrupt, .constraint {
            return .failure(SearchFileRefusal(reason: .damaged))
        }
        defer { connection.close() }
        do {
            return try read(connection, storeCommit: storeCommit)
        } catch let failure as SQLiteFailure where failure.extendedCode == 8202 || [11, 26].contains(failure.extendedCode & 0xFF) {
            return .failure(SearchFileRefusal(reason: .damaged))
        }
    }

    /// The file's version, applied commit and sealed writes, read through `connection`.
    private static func read(_ connection: SQLiteConnection, storeCommit: Int64) throws -> Result<UInt64, SearchFileRefusal> {
        let version = try integer("PRAGMA search.user_version", on: connection) ?? 0
        guard version == SearchFileModule.currentVersion.value else {
            return .failure(SearchFileRefusal(reason: .otherVersion(version)))
        }
        let fileCommit = try integer(
            "SELECT value FROM search.search_meta WHERE key = '\(SearchMetaKey.appliedCommit.rawValue)'", on: connection) ?? 0
        guard fileCommit >= storeCommit else {
            return .failure(SearchFileRefusal(reason: .behindTheStore))
        }
        let sealed = try integer(
            "SELECT value FROM search.search_meta WHERE key = '\(SearchMetaKey.sealedWrites.rawValue)'", on: connection) ?? 0
        return .success(UInt64(clamping: sealed))
    }

    /// Whether `file` is missing or empty.
    private static func isEmpty(_ file: URL) -> Bool {
        let attributes = try? FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))
        return ((attributes?[.size] as? NSNumber)?.int64Value ?? 0) == 0
    }

    /// One integer a statement returns, nil when it returns no row.
    private static func integer(_ sql: String, on connection: SQLiteConnection) throws -> Int64? {
        let statement = try connection.prepareUncached(sql)
        guard try statement.step() == .row, case .integer(let value) = statement.column(at: 0) else {
            return nil
        }
        return value
    }
}

/// Why opening the search file failed.
package enum SearchFileOpeningError: Error, Sendable, Equatable {
    /// The new file, created after the old one was thrown away, was refused too.
    case newFileRefused(SearchFileOpening.Reason)
}

/// The account store's writer for opening the search file and recording its completed move.
package protocol SearchFileStateWriting: Sendable {
    /// Runs `body` in one store write transaction.
    func writeSearchState<Value: Sendable>(_ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value) async throws(StoreFailure) -> Value
}

/// One file's identity with its page key.
struct SearchFileKey: Sendable {
    /// The identity.
    let identity: SearchFileIdentity
    /// The page key.
    let key: PageKey
}

/// The recorded files with their page keys, derived inside one store transaction.
struct SearchFileKeys: Sendable {
    /// The current file (recorded first when the account had none).
    let current: SearchFileKey
    /// A key change's next file.
    let pending: SearchFileKey?
    /// The file before the last key change.
    let previous: SearchFileKey?
    /// The commit the store saw the file hold durably (`SearchStateKey.appliedCommit`), 0 when none.
    let appliedCommit: Int64

    /// Every candidate, newest generation first.
    var all: [SearchFileKey] {
        ([current] + [pending, previous].compactMap(\.self)).sorted { $0.identity.generation > $1.identity.generation }
    }

    /// The recorded files and their keys; a first file is recorded when there is none.
    static func read(in txn: inout WriteTransaction) throws(StoreFailure) -> SearchFileKeys {
        let current: SearchFileIdentity
        if let recorded = try SearchFileGenerations.current(in: txn) {
            current = recorded
        } else {
            current = try SearchFileGenerations.startNew(in: &txn)
        }
        var pending: SearchFileKey?
        if let identity = try SearchFileGenerations.pending(in: txn) {
            pending = SearchFileKey(identity: identity, key: try key(of: identity, in: txn))
        }
        var previous: SearchFileKey?
        if let identity = try SearchFileGenerations.previous(in: txn) {
            previous = SearchFileKey(identity: identity, key: try key(of: identity, in: txn))
        }
        return SearchFileKeys(
            current: SearchFileKey(identity: current, key: try key(of: current, in: txn)),
            pending: pending,
            previous: previous,
            appliedCommit: try txn.query(SearchGenerationSQL.stateInteger, SearchStateKey.appliedCommit.rawValue).first ?? 0)
    }

    /// The page key of `identity`.
    static func key(of identity: SearchFileIdentity, in txn: borrowing WriteTransaction) throws(StoreFailure) -> PageKey {
        try SearchFileGenerations.pageKey(of: identity, in: txn)
    }
}

extension SearchFileGenerations {
    /// The page key of the file `identity`, derived inside the store (DC 2.8.3): what a key change builds its next file
    /// under, and what the opening attaches each candidate with.
    package static func pageKey(of identity: SearchFileIdentity, in txn: borrowing WriteTransaction) throws(StoreFailure) -> PageKey {
        guard let key = PageKey(try txn.derivedKey(.searchPages(generation: identity.generation, salt: identity.salt))) else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "a search page key could not be derived"))
        }
        return key
    }
}

/// Why a file was refused, as an error for `Result`.
struct SearchFileRefusal: Error, Sendable {
    /// The reason.
    let reason: SearchFileOpening.Reason
}

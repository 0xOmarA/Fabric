package import FabricCore
package import FabricSQLite
package import FabricStore
internal import Foundation
internal import os

/// Authenticate the current file before opening its readers. If the file or
/// its checkpoint is lost, rebuild under a new salt. A WAL ahead of the last
/// checkpoint is normal and the outbox can replay lost commits.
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
        case writeLimit
    }

    package struct Opened: Sendable {
        /// How connections attach it.
        package let attachment: SearchFileAttachment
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
        let (identity, key, applied, existed) = try await state.writeSearchState { txn throws(StoreFailure) in
            let recorded = try SearchFileGenerations.current(in: txn)
            let identity = if let recorded { recorded } else { try SearchFileGenerations.startNew(in: &txn) }
            let applied = try txn.query(SearchGenerationSQL.stateInteger, SearchStateKey.appliedCommit.rawValue).first ?? 0
            return (identity, try SearchFileGenerations.pageKey(of: identity, in: txn), applied, recorded != nil)
        }
        let created = isEmpty(paths.searchFile)
        if created && existed {
            // A missing file must not inherit a completed move or reuse the old page key.
            return try await replace(paths: paths, state: state, connect: connect, because: .damaged)
        }
        if !created && !key.opensFile(at: SealedPageVFS.resolvedPath(paths.searchFile)) {
            return try await replace(paths: paths, state: state, connect: connect, because: .unknownKey)
        }
        switch try check(SearchFileAttachment(file: paths.searchFile, key: key, sealedBefore: 0), storeCommit: applied, connect: connect) {
        case .success(let sealedWrites):
            guard SealedWriteBudget.standard.state(after: sealedWrites) == .withinBudget else {
                return try await replace(paths: paths, state: state, connect: connect, because: .writeLimit)
            }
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
        let (identity, key) = try await state.writeSearchState { txn throws(StoreFailure) in
            let identity = try SearchFileGenerations.startNew(in: &txn)
            return (identity, try SearchFileGenerations.pageKey(of: identity, in: txn))
        }
        try SearchFileAttachment.discard(paths.searchFile)
        let attachment = SearchFileAttachment(file: paths.searchFile, key: key, sealedBefore: 0)
        if case .failure(let refusal) = try check(attachment, storeCommit: 0, connect: connect) {
            throw SearchFileOpeningError.newFileRefused(refusal.reason)
        }
        return Opened(attachment: attachment, identity: identity, outcome: .replaced(reason))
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

extension SearchFileGenerations {
    package static func pageKey(of identity: SearchFileIdentity, in txn: borrowing WriteTransaction) throws(StoreFailure) -> PageKey {
        guard let key = PageKey(try txn.derivedKey(.searchPages(generation: identity.generation, salt: identity.salt))) else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "a search page key could not be derived"))
        }
        return key
    }
}

/// Why a file was refused, as an error for `Result`.
struct SearchFileRefusal: Error, Sendable {
    let reason: SearchFileOpening.Reason
}

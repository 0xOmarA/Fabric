package import FabricCore
internal import os

/// The command inbox of one account: any process appends, the owner reads and deletes imported rows
/// (backbone 3.1, 4.2).
///
/// Appends are power-safe commits (backbone 2.4) on the inbox's own queue, so a command survives a power cut
/// once `append` returns, and sync transactions never delay it. The envelope is sealed under the account's
/// key with the command ID as row key. Exactly-once import rests on the account store's `imported_command`
/// tombstone (FabricWork), not on this database.
///
/// ```swift
/// let inbox = try await InboxWriter.open(paths, profile: .app, sealing: keys, modules: try .inbox)
/// let appended = try await inbox.append(command)
/// ```
package struct InboxWriter: Sendable {
    /// The inbox database.
    package let database: SharedDatabase

    /// Opens (creating the file if missing) the inbox of an account with this build's inbox modules. The account
    /// directory is never created: an account whose directory is missing (never created, or retired by the logout
    /// journal's wipe, EI 1.11) has no inbox, and the open fails `io(code: 14)` with nothing written.
    package static func open(
        _ paths: AccountPaths, profile: ConnectionProfile, sealing: any SealingKeyProvider,
        modules: SchemaModuleSet, build: BuildNumber = BuildIdentity.buildNumber
    ) async throws(StoreFailure) -> InboxWriter {
        let opening = try await SharedDatabase.open(
            paths.inbox, kind: .inbox, modules: modules, profile: profile, sealing: .provider(sealing), build: build)
        return InboxWriter(database: opening.database)
    }

    /// Durably records a command; returns after the power-safe commit.
    package func append(_ command: InboxCommand) async throws(StoreFailure) -> InboxAppend {
        let appended = try await database.write { transaction throws(StoreFailure) in
            let sealed = try transaction.seal(
                command.envelope, column: InboxModule.payloadColumn, rowKey: command.id.bytes)
            let lane: String? =
                switch command.lane {
                case .independent: nil
                case .serial(let key): key
                }
            let positions = try transaction.query(
                InboxInsertQuery.insert,
                Parameters(
                    command.id.bytes, command.kind.rawValue, command.payloadVersion.value, lane, sealed,
                    command.origin.rawValue, command.trace, command.stamp?.wall, command.stamp?.boot, command.stamp?.continuous,
                    command.stamp?.build))
            return positions.first.map { InboxAppend.appended(InboxSequence(value: $0)) } ?? .alreadyPresent
        }
        Log.intents.info("command \(command.id, privacy: .public) recorded in the inbox")
        return appended
    }

    /// Up to `limit` rows in arrival order, each readable or reported as unreadable.
    package func entries(limit: Int) async throws(StoreFailure) -> [InboxEntry] {
        try await database.read { transaction throws(StoreFailure) in
            try transaction.query(InboxSelectQuery.oldest, Int64(limit)).map { row throws(StoreFailure) in
                try row.entry(unsealingWith: transaction)
            }
        }
    }

    /// Up to `limit` rows whose `seq` is greater than `sequence`, in arrival order, each readable or reported as
    /// unreadable like `entries(limit:)`.
    ///
    /// Lets the importer page past rows that stay in the inbox (an unknown kind, a waiting lane) without
    /// re-reading them from the oldest row on every page. `seq` is a reusable rowid (`INTEGER PRIMARY KEY`
    /// without `AUTOINCREMENT`): once the row holding the largest `seq` is deleted, the next append may reuse
    /// that number, so a sequence is a cursor within one scan, never a durable identity of a command or a
    /// watermark that later appends are guaranteed to exceed; `CommandID` is the identity.
    package func entries(after sequence: InboxSequence, limit: Int) async throws(StoreFailure) -> [InboxEntry] {
        try await database.read { transaction throws(StoreFailure) in
            try transaction.query(InboxSelectAfterQuery.after, Parameters(sequence.value, Int64(limit))).map {
                row throws(StoreFailure) in
                try row.entry(unsealingWith: transaction)
            }
        }
    }

    /// Every row of `kind`, in arrival order, each readable or reported as unreadable (the importer reads the
    /// withdrawals before it imports anything, agent access 7.3).
    package func entries(ofKind kind: InboxCommandKind) async throws(StoreFailure) -> [InboxEntry] {
        try await database.read { transaction throws(StoreFailure) in
            try transaction.query(InboxSelectKindQuery.ofKind, kind.rawValue).map { row throws(StoreFailure) in
                try row.entry(unsealingWith: transaction)
            }
        }
    }

    /// Deletes imported rows (the owner, after the import transaction committed, backbone 4.2).
    package func deleteImported(_ ids: [CommandID]) async throws(StoreFailure) {
        try await database.write { transaction throws(StoreFailure) in
            for id in ids {
                try transaction.execute(InboxDeleteStatement.delete, id.bytes)
            }
        }
    }
}

/// A `command` row before its envelope is unsealed.
private struct InboxStoredRow: SQLRowDecodable, Sendable {
    /// `seq`.
    let sequence: InboxSequence
    /// `command_id`, validated.
    let id: CommandID
    /// `kind`.
    let kind: InboxCommandKind
    /// `payload_version`, validated.
    let payloadVersion: PayloadVersion
    /// `lane`.
    let lane: InboxLane
    /// `payload`, sealed.
    let payload: SealedBlob
    /// `origin`.
    let origin: InboxOrigin
    /// `trace`, validated.
    let trace: TraceID
    /// The stamp's columns; nil when `written_at` is `NULL` (an older build wrote the row).
    let stamp: InboxStamp?

    /// Decodes the twelve columns of `InboxSelectQuery`, `InboxSelectAfterQuery` and `InboxSelectKindQuery`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        sequence = InboxSequence(value: try row.int64(0))
        let rawID = try row.blob(1)
        kind = InboxCommandKind(try row.text(2))
        let rawVersion = try row.int64(3)
        lane = try row.optionalText(4).map(InboxLane.serial) ?? .independent
        payload = try row.sealed(5)
        let rawOrigin = try row.text(6)
        origin = ProcessRole(rawValue: rawOrigin).map(InboxOrigin.role) ?? .unknown(rawOrigin)
        let rawTrace = try row.blob(7)
        let writtenAt = try row.optionalInt64(8)
        let writtenBoot = try row.optionalBlob(9)
        let writtenMono = try row.optionalInt64(10)
        let writtenBuild = try row.optionalBlob(11)
        stamp = writtenAt.map { wall in InboxStamp(wall: wall, boot: writtenBoot, continuous: writtenMono, build: writtenBuild ?? []) }
        do {
            id = try CommandID(bytes: rawID)
        } catch {
            throw row.failure(1, .outOfRange)
        }
        do {
            payloadVersion = try PayloadVersion(rawVersion)
        } catch {
            throw row.failure(3, .outOfRange)
        }
        do {
            trace = try TraceID(bytes: rawTrace)
        } catch {
            throw row.failure(7, .outOfRange)
        }
    }

    /// The entry: the row with its envelope unsealed, or `unreadable` when only this row's envelope fails.
    func entry(unsealingWith transaction: borrowing DatabaseTransaction) throws(StoreFailure) -> InboxEntry {
        do {
            let envelope = try transaction.unseal(payload, column: InboxModule.payloadColumn, rowKey: id.bytes)
            return .readable(
                InboxRow(
                    sequence: sequence, id: id, kind: kind, payloadVersion: payloadVersion, lane: lane,
                    envelope: envelope, origin: origin, trace: trace, stamp: stamp))
        } catch .corruptRow(let location) {
            return .unreadable(sequence, id, location)
        }
    }
}

/// Appends a command.
private enum InboxInsertQuery: StoreQuery {
    /// Inserts unless the command ID is present, returning the new `seq`.
    case insert

    /// ID, kind, payload version, lane, sealed payload, origin, trace and the stamp's four columns.
    typealias Bindings = Parameters<[UInt8], String, Int64, String?, SealedBlob, String, TraceID, Int64?, [UInt8]?, Int64?, [UInt8]?>
    /// The new `seq`.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO command (command_id, kind, payload_version, lane, payload, origin, trace, written_at, written_boot, written_mono,
          written_build)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT (command_id) DO NOTHING RETURNING seq
        """
    }
    /// The inbox module.
    var module: SchemaModuleID { .inbox }
}

/// Reads the oldest rows.
private enum InboxSelectQuery: StoreQuery {
    /// Rows in `seq` order, limited.
    case oldest

    /// The limit.
    typealias Bindings = Int64
    /// One stored row.
    typealias Row = InboxStoredRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT seq, command_id, kind, payload_version, lane, payload, origin, trace, written_at, written_boot, written_mono,
          written_build
        FROM command ORDER BY seq LIMIT ?
        """
    }
    /// The inbox module.
    var module: SchemaModuleID { .inbox }
}

/// Reads the rows after a position, a range scan of the rowid.
private enum InboxSelectAfterQuery: StoreQuery {
    /// Rows with a greater `seq`, in `seq` order, limited.
    case after

    /// The position the page starts after, and the limit.
    typealias Bindings = Parameters<Int64, Int64>
    /// One stored row.
    typealias Row = InboxStoredRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT seq, command_id, kind, payload_version, lane, payload, origin, trace, written_at, written_boot, written_mono,
          written_build FROM command
        WHERE seq > ? ORDER BY seq LIMIT ?
        """
    }
    /// The inbox module.
    var module: SchemaModuleID { .inbox }
}

/// Reads the rows of one kind.
private enum InboxSelectKindQuery: StoreQuery {
    /// Rows of the kind, in `seq` order.
    case ofKind

    /// The kind.
    typealias Bindings = String
    /// One stored row.
    typealias Row = InboxStoredRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT seq, command_id, kind, payload_version, lane, payload, origin, trace, written_at, written_boot, written_mono,
          written_build
        FROM command WHERE kind = ? ORDER BY seq
        """
    }
    /// The inbox module.
    var module: SchemaModuleID { .inbox }
}

/// Deletes an imported row.
private enum InboxDeleteStatement: StoreStatement {
    /// By command ID.
    case delete

    /// The command ID.
    typealias Bindings = [UInt8]

    /// The SQL.
    var sql: StaticString { "DELETE FROM command WHERE command_id = ?" }
    /// The inbox module.
    var module: SchemaModuleID { .inbox }
}

internal import FabricCrypto
package import FabricStore

/// The repository of `identity_operation` (EI 1.5, 1.28): one row per identity operation, keyed by its intent
/// ID, holding the operation's kind, the journal step it stands at and its sealed material.
///
/// The row is written in the transaction that creates the intent, so the material exists before any request;
/// every step change is mirrored into `step` in the step's own transaction, so a reader (the settings sheet,
/// the configuration verdict's `publicKeysNotPublished`) sees where the operation stands. When the operation
/// ends, its material is replaced by an empty sealed value and `step` records the end, which the sheet shows
/// until the user dismisses it. Every write marks `trust` at the account, the input of the verdict.
///
/// ```swift
/// try IdentityJournal.insert(id, kind: .resetIdentity, material: .reset(seeds, key), in: &txn)
/// let material = try IdentityJournal.material(of: id, in: txn)
/// try IdentityJournal.end(id, .succeeded, in: &txn)
/// ```
enum IdentityJournal {
    /// Writes a new operation's row at its first step.
    static func insert(_ operation: IntentID, kind: IdentityOperationKind, material: OperationMaterial, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        let sealed = try CryptoStateCodec.seal(material, at: location(of: operation), in: txn)
        try txn.execute(
            JournalInsert.insert, Parameters(operation.bytes, kind.code, JournalStepCode.running(.first).rawValue, sealed),
            effect: Self.effect)
    }

    /// The operation's material; a row that is gone is a Fabric bug for the caller to fail on.
    static func material<Source: CryptoStateSource & ~Copyable>(of operation: IntentID, in source: borrowing Source)
        throws(StoreFailure) -> OperationMaterial
    {
        guard let bytes = try source.query(JournalMaterialRead.one, operation.bytes).first else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "identity operation without a journal row"))
        }
        return try CryptoStateCodec.open(SealedBlob(bytes: bytes), as: OperationMaterial.self, at: location(of: operation), in: source)
    }

    /// Mirrors the operation's journal step.
    static func record(_ step: JournalStepCode, of operation: IntentID, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(JournalStepUpdate.step, Parameters(step.rawValue, operation.bytes), effect: Self.effect)
    }

    /// Ends the operation: drops the material (EI 1.28 step 13) and records how it ended. An operation that succeeded
    /// after making a random recovery key keeps that key alone, sealed, until the person confirms they saved it
    /// (`keeping`, `confirmKeptKey`): the key is shown once, and a page left before it arrived, a quit or an action's
    /// deadline must not leave recovery set up with a key nobody holds. Any operation that changes the recovery key or
    /// re-encrypts under it and succeeds forgets the key an earlier operation kept: it no longer opens recovery, or the
    /// person just entered it.
    static func end(_ operation: IntentID, _ end: IdentityOperationEnd, keeping kept: SecretStorageKey? = nil, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        if end == .succeeded, case .row(let kind, _) = try status(of: operation, in: txn), kind.keepsMadeKey {
            for earlier in try keptKeys(in: txn) where earlier.operation != operation {
                try confirmKeptKey(earlier.operation, in: &txn)
            }
        }
        let material: OperationMaterial = kept.map { .secretStorageKey($0) } ?? .empty
        let sealed = try CryptoStateCodec.seal(material, at: location(of: operation), in: txn)
        try txn.execute(
            JournalEndUpdate.ended, Parameters(JournalStepCode.ended(end).rawValue, sealed, operation.bytes), effect: Self.effect)
    }

    /// The recovery keys ended operations keep until the person confirms them, oldest operation first: at most one
    /// while every end goes through `end(_:_:keeping:in:)`.
    static func keptKeys<Source: CryptoStateSource & ~Copyable>(in source: borrowing Source) throws(StoreFailure) -> [KeptKey] {
        var kept: [KeptKey] = []
        for row in try source.query(JournalAllRead.all, NoBindings()) where row.kind.keepsMadeKey {
            guard case .ended(.succeeded) = try JournalStepCode(stored: row.step), let id = try? IntentID(bytes: row.operation),
                case .secretStorageKey(let key) = try material(of: id, in: source)
            else {
                continue
            }
            kept.append(KeptKey(operation: id, key: key))
        }
        return kept
    }

    /// Forgets the key `operation` kept: its material becomes empty, as every other ended operation's is. A row that
    /// kept nothing, or is gone, is left as it is.
    static func confirmKeptKey(_ operation: IntentID, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .row(_, .ended(let end)) = try status(of: operation, in: txn) else {
            return
        }
        let sealed = try CryptoStateCodec.seal(OperationMaterial.empty, at: location(of: operation), in: txn)
        try txn.execute(
            JournalEndUpdate.ended, Parameters(JournalStepCode.ended(end).rawValue, sealed, operation.bytes), effect: Self.effect)
    }

    /// Ends `resetBackup` with `consentRequired` (EI 1.27, C73): drops the material and keeps the server's key count
    /// the consent must name. `end(_:_:)` cannot record this end: the row's check ties the count to it.
    static func endAskingConsent(_ operation: IntentID, keysAtRisk: Int64, in txn: inout WriteTransaction) throws(StoreFailure) {
        let sealed = try CryptoStateCodec.seal(OperationMaterial.empty, at: location(of: operation), in: txn)
        try txn.execute(
            JournalConsentUpdate.ended, Parameters(JournalStepCode.ended(.consentRequired).rawValue, sealed, keysAtRisk, operation.bytes),
            effect: Self.effect)
    }

    /// The consent an ended operation asks for: the key count of a `consentRequired` end, nothing for every other
    /// state or a missing row.
    static func consentRequest<Source: CryptoStateSource & ~Copyable>(of operation: IntentID, in source: borrowing Source)
        throws(StoreFailure) -> BackupConsentRequest
    {
        guard let count = try source.query(JournalConsentRead.one, operation.bytes).first else {
            return .none
        }
        return .keysAtRisk(count)
    }

    /// Deletes the operation's row (the user dismissed its end, or it was cancelled before it changed anything).
    static func delete(_ operation: IntentID, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(JournalDeleteOne.one, operation.bytes, effect: Self.effect)
    }

    /// Where the operation stands, when it has a row.
    static func status<Source: CryptoStateSource & ~Copyable>(of operation: IntentID, in source: borrowing Source)
        throws(StoreFailure) -> JournalStatus
    {
        guard let row = try source.query(JournalHeaderRead.one, operation.bytes).first else {
            return .noRow
        }
        return .row(row.kind, try JournalStepCode(stored: row.step))
    }

    /// The first running operation whose generated cross-signing keys are not confirmed published yet
    /// (EI 1.26 `publicKeysNotPublished`).
    static func unpublishedIdentity<Source: CryptoStateSource & ~Copyable>(in source: borrowing Source) throws(StoreFailure)
        -> UnpublishedIdentity
    {
        for row in try source.query(JournalAllRead.all, NoBindings()) where row.kind.publishesIdentity {
            guard case .running(let step) = try JournalStepCode(stored: row.step), step <= JournalStepNumber.confirmation,
                let id = try? IntentID(bytes: row.operation)
            else {
                continue
            }
            return .pending(id)
        }
        return .nothingPending
    }

    /// The `bootstrapCrossSigning` whose journal recorded `succeeded`, if one did (its row stays until the user
    /// dismisses it): this store published an identity, so a later read of "no master key" is a stale own query, not
    /// a reason to bootstrap again (EI 1.12, 1.28).
    static func succeededBootstrap<Source: CryptoStateSource & ~Copyable>(in source: borrowing Source) throws(StoreFailure)
        -> BootstrapHistory
    {
        for row in try source.query(JournalAllRead.all, NoBindings()) where row.kind == .bootstrapCrossSigning {
            guard case .ended(.succeeded) = try JournalStepCode(stored: row.step), let id = try? IntentID(bytes: row.operation) else {
                continue
            }
            return .succeeded(id)
        }
        return .neverSucceeded
    }

    /// Removes the rows of running operations whose intent no longer exists (cancelled before their first
    /// request), so no material outlives its operation.
    static func sweepOrphans(in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(JournalDeleteOrphans.orphans, NoBindings(), effect: Self.effect)
    }

    /// The sealed location of an operation's material.
    static func location(of operation: IntentID) -> SealedLocation {
        SealedLocation(table: "identity_operation", column: "material", rowKey: operation.bytes)
    }

    /// Journal writes change the configuration verdict's input.
    private static var effect: StatementEffect { .changes([.trust: [.account]]) }
}

/// Where an operation stands as its journal row says.
enum JournalStatus: Sendable, Equatable {
    /// No row: never started, or dismissed.
    case noRow
    /// The row's kind and step.
    case row(IdentityOperationCode, JournalStepCode)
}

/// A recovery key an ended operation keeps until the person confirms they saved it.
struct KeptKey: Sendable {
    /// The operation that made it.
    let operation: IntentID
    /// The key.
    let key: SecretStorageKey
}

extension IdentityOperationCode {
    /// Whether an operation of this kind may keep the key it made after it ended (`IdentityJournal.end`).
    fileprivate var keepsMadeKey: Bool {
        switch self {
        case .setupRecovery, .changeRecoveryKey, .resetIdentity: true
        case .bootstrapCrossSigning, .adoptIdentity, .adoptBackupKey, .enableBackup, .disableBackup, .resetBackup, .removeOtherCopies: false
        }
    }
}

/// Whether an operation holds generated cross-signing keys that are not confirmed published.
package enum UnpublishedIdentity: Sendable, Equatable {
    /// None.
    case nothingPending
    /// This operation does; resuming it finishes the publication.
    case pending(IntentID)
}

/// Whether this store's journal holds a `bootstrapCrossSigning` that succeeded.
package enum BootstrapHistory: Sendable, Equatable {
    /// None did, or its row was dismissed.
    case neverSucceeded
    /// This operation published the identity.
    case succeeded(IntentID)
}

/// One `identity_operation` row's public columns.
private struct JournalHeaderRow: SQLRowDecodable, Sendable {
    /// `operation_id`.
    let operation: [UInt8]
    /// `kind`.
    let kind: IdentityOperationCode
    /// `step`.
    let step: Int64

    /// Decodes `operation_id, kind, step`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        operation = try row.blob(0)
        kind = try row.code(IdentityOperationCode.self, 1)
        step = try row.int64(2)
    }
}

/// Reads one row's sealed material.
private enum JournalMaterialRead: StoreQuery {
    /// By operation ID.
    case one

    /// The operation ID.
    typealias Bindings = [UInt8]
    /// The sealed material.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT material FROM identity_operation WHERE operation_id = ?1" }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Reads one row's public columns.
private enum JournalHeaderRead: StoreQuery {
    /// By operation ID.
    case one

    /// The operation ID.
    typealias Bindings = [UInt8]
    /// The header.
    typealias Row = JournalHeaderRow

    /// The SQL.
    var sql: StaticString { "SELECT operation_id, kind, step FROM identity_operation WHERE operation_id = ?1" }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Reads every row's public columns.
private enum JournalAllRead: StoreQuery {
    /// Every row.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The header.
    typealias Row = JournalHeaderRow

    /// The SQL.
    var sql: StaticString { "SELECT operation_id, kind, step FROM identity_operation ORDER BY operation_id" }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Inserts a row.
private enum JournalInsert: StoreStatement {
    /// The insert.
    case insert

    /// ID, kind, step, sealed material.
    typealias Bindings = Parameters<[UInt8], IdentityOperationCode, Int64, SealedBlob>

    /// The SQL.
    var sql: StaticString { "INSERT INTO identity_operation (operation_id, kind, step, material) VALUES (?1, ?2, ?3, ?4)" }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Updates a row's step.
private enum JournalStepUpdate: StoreStatement {
    /// The step.
    case step

    /// Step and ID.
    typealias Bindings = Parameters<Int64, [UInt8]>

    /// The SQL.
    var sql: StaticString { "UPDATE identity_operation SET step = ?1 WHERE operation_id = ?2" }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Records a row's end.
private enum JournalEndUpdate: StoreStatement {
    /// Step and emptied material.
    case ended

    /// Step, material and ID.
    typealias Bindings = Parameters<Int64, SealedBlob, [UInt8]>

    /// The SQL.
    var sql: StaticString { "UPDATE identity_operation SET step = ?1, material = ?2 WHERE operation_id = ?3" }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Records a `consentRequired` end with its count.
private enum JournalConsentUpdate: StoreStatement {
    /// Step, emptied material and count.
    case ended

    /// Step, material, count and ID.
    typealias Bindings = Parameters<Int64, SealedBlob, Int64, [UInt8]>

    /// The SQL.
    var sql: StaticString { "UPDATE identity_operation SET step = ?1, material = ?2, keys_at_risk = ?3 WHERE operation_id = ?4" }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Reads the count a `consentRequired` end names.
private enum JournalConsentRead: StoreQuery {
    /// By operation ID.
    case one

    /// The operation ID.
    typealias Bindings = [UInt8]
    /// The count.
    typealias Row = Int64

    /// The SQL; only a row that ended `consentRequired` has a count (the table's check).
    var sql: StaticString { "SELECT keys_at_risk FROM identity_operation WHERE operation_id = ?1 AND keys_at_risk IS NOT NULL" }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Deletes one row.
private enum JournalDeleteOne: StoreStatement {
    /// By operation ID.
    case one

    /// The operation ID.
    typealias Bindings = [UInt8]

    /// The SQL.
    var sql: StaticString { "DELETE FROM identity_operation WHERE operation_id = ?1" }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Deletes running rows whose intent is gone.
private enum JournalDeleteOrphans: StoreStatement {
    /// Every orphan.
    case orphans

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString { "DELETE FROM identity_operation WHERE step < 1000 AND operation_id NOT IN (SELECT intent_id FROM intent)" }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

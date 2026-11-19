package import FabricCore
package import FabricJSON
package import FabricProtocol
package import FabricStore

/// The repository of `backup_state` (EI 1.5, 1.27): the server's current backup version as last read, its
/// trust, the user's preference from `m.key_backup`, and the backup generation.
///
/// The generation is what makes a version change constant time (C72, element-web#26892): a session needs
/// uploading when its `backed_up_gen` is absent or older than the generation, so moving to a new version is
/// one `generation + 1` on this single row and never touches `inbound_megolm`. Every write marks `keyBackup`
/// at the account scope, which the configuration verdict and the UI read.
///
/// ```swift
/// let state = try BackupStateStore.current(in: snapshot)
/// let change = try BackupStateStore.recordRead(.known(version), trust: trust, in: &txn)
/// ```
package enum BackupStateStore {
    /// The stored state; a store whose row does not exist yet has never read a version.
    package static func current<Source: CryptoStateSource & ~Copyable>(in source: borrowing Source) throws(StoreFailure)
        -> BackupState
    {
        try source.query(BackupStateQuery.current, NoBindings()).first ?? BackupState.initial
    }

    /// Records what `GET /room_keys/version` answered, with the trust evaluated for it, in one statement: a
    /// version other than the one known before advances the generation, so every session becomes eligible for
    /// upload to it at once.
    @discardableResult
    package static func recordRead(_ read: BackupVersionRead, trust: BackupTrustCode, in txn: inout WriteTransaction)
        throws(StoreFailure) -> BackupVersionChange
    {
        let before = try current(in: txn)
        let change: BackupVersionChange =
            switch (before.version.named, read) {
            case (.some(let held), .known(let fresh)) where held == fresh.version: .sameVersion
            case (.some(let held), .unusable(let fresh)) where held == fresh: .sameVersion
            case (_, .known), (_, .unusable): .newVersion
            case (_, .confirmedAbsent): .noVersion
            }
        let generation =
            switch change {
            case .newVersion: try before.generation.next()
            case .sameVersion, .noVersion: before.generation
            }
        switch read {
        case .known(let version):
            try txn.execute(
                StateUpsert.upsert,
                Parameters(
                    version.version.rawValue as String?, BackupReadState.known, version.rawAuthData as [UInt8]?, trust,
                    generation.value, before.preference),
                effect: Self.effect)
        case .unusable(let version):
            try txn.execute(
                StateUpsert.upsert,
                Parameters(
                    version.rawValue as String?, BackupReadState.unusable, [UInt8]?.none, BackupTrustCode.notApplicable,
                    generation.value, before.preference),
                effect: Self.effect)
        case .confirmedAbsent:
            try txn.execute(
                StateUpsert.upsert,
                Parameters(
                    String?.none, BackupReadState.confirmedAbsent, [UInt8]?.none, BackupTrustCode.notApplicable, generation.value,
                    before.preference),
                effect: Self.effect)
        }
        // A version Fabric cannot read keeps every held copy: the server has a backup, and its key is unknown, so no copy
        // can be judged as belonging to another version (the audit's Y-1).
        switch (change, read) {
        case (.newVersion, .known(let version)): try HeldBackupCopies.keepOnly(version.version, in: &txn)
        case (.noVersion, _): try HeldBackupCopies.keepOnly(nil, in: &txn)
        case (.sameVersion, _), (.newVersion, .confirmedAbsent), (.newVersion, .unusable): break
        }
        return change
    }

    /// Records what a version read said of the keys the backup holds (`etag`, `count`), replacing the mark of any earlier
    /// read. The write marks `keyBackup`, so the retry timer of the on-demand fetch looks at it (`BackupFetchRetries`).
    package static func recordKeys(_ mark: BackupKeysMark, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(MarkUpsert.upsert, Parameters(mark.version.rawValue, mark.etag, mark.count), effect: Self.effect)
    }

    /// The mark the last version read that named a version left, absent before the first.
    package static func keysMark<Source: CryptoStateSource & ~Copyable>(in source: borrowing Source) throws(StoreFailure) -> BackupKeysMark? {
        try source.query(MarkQuery.current, NoBindings()).first
    }

    /// Records a newly evaluated trust for the version held.
    package static func setTrust(_ trust: BackupTrustCode, in txn: inout WriteTransaction) throws(StoreFailure) {
        try ensureRow(in: &txn)
        try txn.execute(TrustUpdate.update, trust, effect: Self.effect)
    }

    /// Records the user's preference from `m.key_backup`.
    package static func setPreference(_ preference: BackupPreference, in txn: inout WriteTransaction) throws(StoreFailure) {
        try ensureRow(in: &txn)
        try txn.execute(PreferenceUpdate.update, preference, effect: Self.effect)
    }

    /// The change every write records: the backup configuration of the account.
    private static let effect = StatementEffect.changes([.keyBackup: [.account]])

    /// Inserts the initial row when the store has none yet.
    private static func ensureRow(in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(InitialInsert.insert, NoBindings(), effect: Self.effect)
    }
}

/// What a store knows about the server's backup, as one value read from one snapshot.
package struct BackupState: Sendable, Equatable {
    /// The version last read.
    package let version: BackupVersionKnowledge
    /// The trust evaluated when it was last read or re-evaluated.
    package let trust: BackupTrustCode
    /// The current generation.
    package let generation: BackupGeneration
    /// What `m.key_backup` says.
    package let preference: BackupPreference

    /// The state of a store that has never read a version.
    static let initial = BackupState(
        version: .neverRead, trust: .notApplicable, generation: BackupGeneration.initial, preference: .unset)

    /// A state from its parts.
    package init(
        version: BackupVersionKnowledge, trust: BackupTrustCode, generation: BackupGeneration, preference: BackupPreference
    ) {
        self.version = version
        self.trust = trust
        self.generation = generation
        self.preference = preference
    }

    /// The known version, when one is known.
    package var known: KnownBackupVersion? {
        switch version {
        case .known(let known): known
        case .neverRead, .confirmedAbsent, .unusable: nil
        }
    }
}

/// What Fabric knows about the server's current backup version.
package enum BackupVersionKnowledge: Sendable, Equatable {
    /// Not read yet.
    case neverRead
    /// The server named this version.
    case known(KnownBackupVersion)
    /// The server has no backup version.
    case confirmedAbsent
    /// The server named this version, whose `auth_data` Fabric cannot read.
    case unusable(BackupVersion)

    /// The version the server named, usable or not.
    var named: BackupVersion? {
        switch self {
        case .known(let known): known.version
        case .unusable(let version): version
        case .neverRead, .confirmedAbsent: nil
        }
    }
}

/// What one read of the current version answered.
package enum BackupVersionRead: Sendable, Equatable {
    /// The server named this version.
    case known(KnownBackupVersion)
    /// The server named this version, but its `auth_data` does not decode (no `public_key`, or not an object).
    case unusable(BackupVersion)
    /// The server answered `M_NOT_FOUND`.
    case confirmedAbsent
}

/// What recording a read changed.
package enum BackupVersionChange: Sendable, Equatable {
    /// The same version as before: nothing to upload again.
    case sameVersion
    /// Another version (or the first one): the generation advanced and every session is eligible again.
    case newVersion
    /// The server has no version.
    case noVersion
}

/// A backup version with its `auth_data`.
package struct KnownBackupVersion: Sendable, Equatable {
    /// The version text.
    package let version: BackupVersion
    /// The decoded `auth_data`.
    package let authData: BackupAuthData
    /// The `auth_data` bytes as the server sent them, which its signatures cover.
    package let rawAuthData: [UInt8]

    /// A version whose `auth_data` arrived as `raw`; a body that is not a valid `auth_data` object throws.
    package init(version: BackupVersion, rawAuthData raw: [UInt8]) throws(JSONDecodingError) {
        self.version = version
        let document: JSONDocument
        do {
            document = try JSONDocument.parse(raw)
        } catch {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.backup.authData.grammar")))
        }
        authData = try BackupAuthData(json: document.root)
        rawAuthData = raw
    }
}

/// `backup_state.generation`: +1 whenever the version uploads go to changes.
package struct BackupGeneration: Sendable, Hashable, Comparable {
    /// The value; 0 before any version was known.
    package let value: Int64

    /// The generation before any version is known.
    static let initial = BackupGeneration(unchecked: 0)

    /// Validates a stored generation.
    package init(_ value: Int64) throws(CounterError) {
        guard value >= 0 else {
            throw .negative(value)
        }
        self.value = value
    }

    /// A value known to be valid.
    private init(unchecked value: Int64) {
        self.value = value
    }

    /// The next generation; the counter never reaches `Int64.max` from Fabric's own writes, so an overflow is
    /// reported as a corrupt row.
    func next() throws(StoreFailure) -> BackupGeneration {
        let (next, overflow) = value.addingReportingOverflow(1)
        guard !overflow else {
            throw .corruptRow(RowLocation(module: .e2ee, column: "backup_state.generation", defect: .outOfRange))
        }
        return BackupGeneration(unchecked: next)
    }

    /// Orders by value.
    package static func < (lhs: Self, rhs: Self) -> Bool { lhs.value < rhs.value }
}

/// Decoding of the one `backup_state` row.
extension BackupState: SQLRowDecodable {
    /// Decodes `version, read_state, auth_data, trust, generation, preference`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        let read = try row.code(BackupReadState.self, 1)
        switch read {
        case .neverRead:
            version = .neverRead
        case .confirmedAbsent:
            version = .confirmedAbsent
        case .unusable:
            guard let text = try row.optionalText(0), let parsed = try? BackupVersion(text) else {
                throw row.failure(0, .outOfRange)
            }
            version = .unusable(parsed)
        case .known:
            guard let text = try row.optionalText(0), let raw = try row.optionalBlob(2),
                let parsed = try? BackupVersion(text), let known = try? KnownBackupVersion(version: parsed, rawAuthData: raw)
            else {
                throw row.failure(2, .outOfRange)
            }
            version = .known(known)
        }
        trust = try row.code(BackupTrustCode.self, 3)
        do {
            generation = try BackupGeneration(try row.int64(4))
        } catch {
            throw row.failure(4, .outOfRange)
        }
        preference = try row.code(BackupPreference.self, 5)
    }
}

/// Reads the row.
private enum BackupStateQuery: StoreQuery {
    /// The one row.
    case current

    /// No parameters.
    typealias Bindings = NoBindings
    /// The row.
    typealias Row = BackupState

    /// The SQL.
    var sql: StaticString { "SELECT version, read_state, auth_data, trust, generation, preference FROM backup_state WHERE id = 1" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Writes a read: the version, its state and auth data, the trust and the generation, keeping the preference.
private enum StateUpsert: StoreStatement {
    /// The upsert.
    case upsert

    /// Version, read state, auth data, trust, generation, preference (for a new row).
    typealias Bindings = Parameters<String?, BackupReadState, [UInt8]?, BackupTrustCode, Int64, BackupPreference>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO backup_state (id, version, read_state, auth_data, trust, generation, preference)
        VALUES (1, ?1, ?2, ?3, ?4, ?5, ?6)
        ON CONFLICT (id) DO UPDATE SET
          version = excluded.version, read_state = excluded.read_state, auth_data = excluded.auth_data,
          trust = excluded.trust, generation = excluded.generation
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Inserts the row of a store that never read a version, unless it exists.
private enum InitialInsert: StoreStatement {
    /// The insert.
    case insert

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString {
        """
        INSERT OR IGNORE INTO backup_state (id, version, read_state, auth_data, trust, generation, preference)
        VALUES (1, NULL, 1, NULL, 5, 0, 1)
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Sets the trust.
private enum TrustUpdate: StoreStatement {
    /// The update.
    case update

    /// The trust.
    typealias Bindings = BackupTrustCode

    /// The SQL.
    var sql: StaticString { "UPDATE backup_state SET trust = ? WHERE id = 1" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Sets the preference.
private enum PreferenceUpdate: StoreStatement {
    /// The update.
    case update

    /// The preference.
    typealias Bindings = BackupPreference

    /// The SQL.
    var sql: StaticString { "UPDATE backup_state SET preference = ? WHERE id = 1" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// What one read of the current backup version said of the keys it holds: the version, its `etag` and its `count`. Two
/// marks of the same version that differ mean the backup's keys changed between the reads (spec: the etag changes
/// whenever the keys change).
package struct BackupKeysMark: Sendable, Equatable, SQLRowDecodable {
    /// The version read.
    package let version: BackupVersion
    /// Its etag, opaque.
    package let etag: String
    /// Its count of keys.
    package let count: Int64

    /// A mark from its parts.
    package init(version: BackupVersion, etag: String, count: Int64) {
        self.version = version
        self.etag = etag
        self.count = count
    }

    /// Decodes `version, etag, key_count`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        guard let version = try? BackupVersion(try row.text(0)) else {
            throw row.failure(0, .outOfRange)
        }
        self.version = version
        etag = try row.text(1)
        count = try row.int64(2)
    }

    /// Whether `later`, read after this mark, shows the backup's keys changed: the same version with another etag or count.
    /// A mark of another version is no change of this backup (a new version is asked through its own fetches).
    package func changed(to later: BackupKeysMark) -> Bool {
        later.version == version && (later.etag != etag || later.count != count)
    }
}

/// Reads the mark.
private enum MarkQuery: StoreQuery {
    /// The one row.
    case current

    /// No parameters.
    typealias Bindings = NoBindings
    /// The mark.
    typealias Row = BackupKeysMark

    /// The SQL.
    var sql: StaticString { "SELECT version, etag, key_count FROM backup_keys_mark WHERE id = 1" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Writes the mark.
private enum MarkUpsert: StoreStatement {
    /// The upsert.
    case upsert

    /// Version, etag, count.
    typealias Bindings = Parameters<String, String, Int64>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO backup_keys_mark (id, version, etag, key_count) VALUES (1, ?1, ?2, ?3)
        ON CONFLICT (id) DO UPDATE SET version = excluded.version, etag = excluded.etag, key_count = excluded.key_count
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

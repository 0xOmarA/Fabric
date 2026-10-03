package import FabricCore
package import FabricStore

/// The crypto side of FabricAccount's `identity_binding` row (EI 1.7): the custody watermark, the last
/// boot session handled and the identity gate.
///
/// FabricAccount creates the row at login and reads it in the custody check; FabricE2EE cannot import
/// FabricAccount (both sit at layer 4), so its own statements address the table by name, labelled with the
/// `account` module that owns it. The watermark advances only through `advanceWatermark`, which every
/// outbound-crypto repository write calls (`OlmAccountStore.reserveKeyIds`, `PreKeyStore.insert`,
/// `OlmSessionStore.insertOutbound` and `storeEncrypted`, `OutboundMegolmStore.create` and
/// `storeEncrypted`), so no code path can advance outbound state without it, and it advances once per
/// transaction however many outbound writes the transaction makes: the statement records the transaction's
/// commit in `watermark_commit` and does nothing when that column already names it.
///
/// ```swift
/// guard case .bound(let binding) = try IdentityBindingStore.binding(in: snapshot) else { ... }
/// if binding.bootSession != current { try IdentityBindingStore.recordBootSessionChange(current, in: &txn) }
/// ```
package enum IdentityBindingStore {
    /// The binding's crypto columns as `source` sees them.
    package static func binding<Source: CryptoStateSource & ~Copyable>(
        in source: borrowing Source
    ) throws(StoreFailure) -> IdentityBindingRead {
        let rows = try source.query(BindingQuery.read, NoBindings())
        guard rows.count <= 1 else {
            throw .corruptRow(RowLocation(module: accountModule, column: "identity_binding.id", defect: .outOfRange))
        }
        return rows.first.map { .bound($0.binding) } ?? .unbound
    }

    /// Records a boot-session change at the owner's first acquisition of that boot session: the new boot
    /// session and a pending gate (EI 1.7). Outbound crypto waits on `trust` at `.account` until the gate is
    /// confirmed, so the write marks it.
    package static func recordBootSessionChange(
        _ bootSession: BootSessionID, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        try requireBinding(in: txn)
        try txn.execute(
            BootSessionStatement.record, Parameters(bootSession.bytes, IdentityGateState.pending),
            effect: .changes([.trust: [.account]]))
    }

    /// Confirms the identity gate for this boot session after the server marker advanced (EI 1.7).
    package static func confirmGate(in txn: inout WriteTransaction) throws(StoreFailure) {
        try requireBinding(in: txn)
        try txn.execute(GateStatement.set, IdentityGateState.confirmed, effect: .changes([.trust: [.account]]))
    }

    /// Advances the custody watermark once in this transaction and returns its value (EI 1.7).
    ///
    /// The first call in a transaction adds one and records the transaction's commit; later calls in the same
    /// transaction find that commit recorded, change nothing and return the same value. A store without a
    /// binding row cannot record outbound state: the call throws and the transaction rolls back, so no
    /// outbound state is ever committed without its watermark.
    static func advanceWatermark(in txn: inout WriteTransaction) throws(StoreFailure) -> CustodyWatermark {
        try txn.execute(WatermarkStatement.advance, NoBindings(), effect: .bookkeeping)
        switch try binding(in: txn) {
        case .bound(let binding): return binding.watermark
        case .unbound: throw unboundFailure
        }
    }

    /// Throws unless the binding row exists.
    private static func requireBinding(in txn: borrowing WriteTransaction) throws(StoreFailure) {
        guard case .bound = try binding(in: txn) else {
            throw unboundFailure
        }
    }

    /// The module owning `identity_binding` (FabricAccount's `SchemaModuleID.account`, which FabricE2EE
    /// cannot import), for statements and failure locations.
    static let accountModule = SchemaModuleID("account")

    /// The failure of a crypto write on a store whose binding row is missing.
    private static let unboundFailure = StoreFailure.constraint(
        ConstraintName(kind: .storeInvariant, detail: "identity_binding has no row; outbound crypto state cannot be recorded"))
}

/// What a transaction knows about the store's identity binding.
package enum IdentityBindingRead: Sendable, Equatable {
    /// The row exists.
    case bound(CryptoBinding)
    /// No row: the store was never bound (an interrupted creation); nothing outbound may be recorded.
    case unbound
}

/// The crypto columns of the identity binding.
package struct CryptoBinding: Sendable, Equatable {
    /// The custody watermark.
    package let watermark: CustodyWatermark
    /// Which commit last advanced it.
    package let lastAdvance: WatermarkAdvance
    /// The boot session of the last boot-session change handled.
    package let bootSession: BootSessionID
    /// The identity gate.
    package let gate: IdentityGateState
}

/// Which commit last advanced the custody watermark (`identity_binding.watermark_commit`).
package enum WatermarkAdvance: Sendable, Equatable {
    /// The watermark is still 0: no outbound crypto state was ever recorded.
    case never
    /// This commit advanced it last; the post-commit mirror compares it with the commit it observes.
    case commit(CommitSeq)
}

/// `kern.bootsessionuuid` as 16 bytes (backbone F20): the boot session an acquisition happens in.
package struct BootSessionID: Sendable, Hashable {
    /// The UUID's 16 bytes.
    package let bytes: [UInt8]

    /// Validates 16 bytes.
    package init(bytes: [UInt8]) throws(IdentifierLengthError) {
        guard bytes.count == 16 else {
            throw .wrongLength(bytes.count)
        }
        self.bytes = bytes
    }
}

/// One `identity_binding` row's crypto columns.
private struct BindingRow: SQLRowDecodable, Sendable {
    /// The decoded columns.
    let binding: CryptoBinding

    /// Decodes `watermark, watermark_commit, boot_session, gate`; a negative counter or a wrong-length boot
    /// session is `corruptRow`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let rawWatermark = try row.int64(0)
        let rawCommit = try row.optionalInt64(1)
        let rawBootSession = try row.blob(2)
        let gate = try row.code(IdentityGateState.self, 3)
        let watermark: CustodyWatermark
        let lastAdvance: WatermarkAdvance
        let bootSession: BootSessionID
        do {
            watermark = try CustodyWatermark(stored: rawWatermark)
        } catch {
            throw row.failure(0, .outOfRange)
        }
        do {
            lastAdvance = try rawCommit.map { raw throws(CounterError) in .commit(try CommitSeq(raw)) } ?? .never
        } catch {
            throw row.failure(1, .outOfRange)
        }
        do {
            bootSession = try BootSessionID(bytes: rawBootSession)
        } catch {
            throw row.failure(2, .outOfRange)
        }
        binding = CryptoBinding(watermark: watermark, lastAdvance: lastAdvance, bootSession: bootSession, gate: gate)
    }
}

/// Reads the binding's crypto columns.
private enum BindingQuery: StoreQuery {
    /// The one row.
    case read

    /// No parameters.
    typealias Bindings = NoBindings
    /// The crypto columns.
    typealias Row = BindingRow

    /// The SQL.
    var sql: StaticString {
        "SELECT watermark, watermark_commit, boot_session, gate FROM identity_binding WHERE id = 1"
    }

    /// `account`, the owner of `identity_binding`.
    var module: SchemaModuleID { IdentityBindingStore.accountModule }
}

/// Advances the watermark once per transaction.
private enum WatermarkStatement: StoreStatement {
    /// `+1` unless `watermark_commit` already names this transaction's commit (`commit_seq + 1`, the value
    /// `FencedWriter` writes just before `COMMIT`).
    case advance

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString {
        """
        UPDATE identity_binding
        SET watermark = watermark + 1,
            watermark_commit = (SELECT commit_seq + 1 FROM store_meta WHERE id = 1)
        WHERE id = 1 AND watermark_commit IS NOT (SELECT commit_seq + 1 FROM store_meta WHERE id = 1)
        """
    }

    /// `account`, the owner of `identity_binding`.
    var module: SchemaModuleID { IdentityBindingStore.accountModule }
}

/// Records a boot-session change.
private enum BootSessionStatement: StoreStatement {
    /// The new boot session and the pending gate.
    case record

    /// Boot session bytes and gate code.
    typealias Bindings = Parameters<[UInt8], IdentityGateState>

    /// The SQL.
    var sql: StaticString { "UPDATE identity_binding SET boot_session = ?, gate = ? WHERE id = 1" }

    /// `account`, the owner of `identity_binding`.
    var module: SchemaModuleID { IdentityBindingStore.accountModule }
}

/// Sets the identity gate.
private enum GateStatement: StoreStatement {
    /// The new gate.
    case set

    /// The gate code.
    typealias Bindings = IdentityGateState

    /// The SQL.
    var sql: StaticString { "UPDATE identity_binding SET gate = ? WHERE id = 1" }

    /// `account`, the owner of `identity_binding`.
    var module: SchemaModuleID { IdentityBindingStore.accountModule }
}

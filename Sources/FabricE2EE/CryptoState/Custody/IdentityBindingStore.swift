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

    /// The account's own user, as the binding row names it through `user_ref` (EI 1.5): the store is bound to one
    /// user for life, so a reader with no composition context (an agent's operation status, agent access 6.3) still
    /// knows whose own membership an own change is.
    ///
    /// A row whose `user_nid` names no `user_ref` row is `corruptRow`.
    package static func user(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> BoundUser {
        switch try identity(in: snapshot) {
        case .bound(let user, _): .bound(user)
        case .unbound: .unbound
        }
    }

    /// The account's own user and this store's device, as the binding row names them (EI 1.5): the store is bound to
    /// both for life. A row whose `user_nid` names no `user_ref` row, or whose device ID is invalid, is `corruptRow`.
    package static func identity(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> BindingIdentity {
        let rows = try snapshot.query(BoundUserQuery.read, NoBindings())
        guard rows.count <= 1 else {
            throw .corruptRow(RowLocation(module: accountModule, column: "identity_binding.id", defect: .outOfRange))
        }
        return rows.first.map { .bound(user: $0.user, device: $0.device) } ?? .unbound
    }

    /// This store's device, as the binding row names it (EI 1.5); an invalid device ID is `corruptRow`. The
    /// rollback marker's entry is keyed by it.
    package static func device<Source: CryptoStateSource & ~Copyable>(in source: borrowing Source) throws(StoreFailure) -> BoundDevice {
        let rows = try source.query(BoundDeviceQuery.read, NoBindings())
        guard rows.count <= 1 else {
            throw .corruptRow(RowLocation(module: accountModule, column: "identity_binding.id", defect: .outOfRange))
        }
        return rows.first.map { .bound($0.device) } ?? .unbound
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

    /// Confirms the identity gate for this boot session after the server marker advanced (EI 1.7): the basis becomes
    /// `serverMarker`, which for a store that was always a member's rewrites the default and for an upgraded guest ends
    /// the gate's local evidence (EI 1.36).
    package static func confirmGate(in txn: inout WriteTransaction) throws(StoreFailure) {
        try setGate(.confirmed, basis: .serverMarker, in: &txn)
    }

    /// Confirms a guest's gate from local evidence (basis `localEvidence`, EI 1.7, 1.36): a guest may not read or write
    /// account data, so it has no server marker.
    package static func confirmGateLocally(in txn: inout WriteTransaction) throws(StoreFailure) {
        try setGate(.confirmed, basis: .localEvidence, in: &txn)
    }

    /// Makes the gate pending, keeping its basis (an upgraded guest's first member acquisition, EI 1.7).
    package static func makeGatePending(in txn: inout WriteTransaction) throws(StoreFailure) {
        try requireBinding(in: txn)
        try txn.execute(GateStatement.set, IdentityGateState.pending, effect: .changes([.trust: [.account]]))
    }

    /// Writes the gate and its basis.
    private static func setGate(_ gate: IdentityGateState, basis: IdentityGateBasis, in txn: inout WriteTransaction) throws(StoreFailure) {
        try requireBinding(in: txn)
        try txn.execute(GateWithBasisStatement.set, Parameters(gate, basis), effect: .changes([.trust: [.account]]))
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

    /// Records `instant` as `device_since`, when this device started receiving, unless one is recorded: the time of the
    /// store's first sync batch, from which `UTDClassifier` tells a message sent before this device from one whose key
    /// has not arrived (EI 1.20). Later calls change nothing.
    static func recordDeviceSince(_ instant: ServerInstant, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(DeviceSinceStatement.record, instant.milliseconds, effect: .bookkeeping)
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

/// Whose store this is and on which device, as its binding row names them.
package enum BindingIdentity: Sendable, Hashable {
    /// The row names this user and device.
    case bound(user: UserId, device: DeviceId)
    /// No row: the store was never bound (an interrupted creation).
    case unbound
}

/// Whose store this is, as its binding row names it.
package enum BoundUser: Sendable, Hashable {
    /// The row names this user.
    case bound(UserId)
    /// No row: the store was never bound (an interrupted creation).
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
    /// What the gate was last confirmed with (EI 1.7, 1.36).
    package let basis: IdentityGateBasis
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

    /// Decodes `watermark, watermark_commit, boot_session, gate, gate_basis`; a negative counter, a wrong-length boot
    /// session or an unknown code is `corruptRow`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let rawWatermark = try row.int64(0)
        let rawCommit = try row.optionalInt64(1)
        let rawBootSession = try row.blob(2)
        let gate = try row.code(IdentityGateState.self, 3)
        let basis = try row.code(IdentityGateBasis.self, 4)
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
        binding = CryptoBinding(watermark: watermark, lastAdvance: lastAdvance, bootSession: bootSession, gate: gate, basis: basis)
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
        "SELECT watermark, watermark_commit, boot_session, gate, gate_basis FROM identity_binding WHERE id = 1"
    }

    /// `account`, the owner of `identity_binding`.
    var module: SchemaModuleID { IdentityBindingStore.accountModule }
}

/// The binding row's user, resolved through `user_ref`, and its device.
private struct BoundUserRow: SQLRowDecodable, Sendable {
    /// The user.
    let user: UserId
    /// The device.
    let device: DeviceId

    /// Decodes `user_id, device_id`; a `NULL` user (a `user_nid` naming no `user_ref` row) or an invalid ID is
    /// `corruptRow`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        guard let text = try row.optionalText(0), let user = try? UserId(text) else {
            throw row.failure(0, .outOfRange)
        }
        guard let device = try? DeviceId(try row.text(1)) else {
            throw row.failure(1, .outOfRange)
        }
        self.user = user
        self.device = device
    }
}

/// The device a store is bound to.
package enum BoundDevice: Sendable, Hashable {
    /// The binding row names this device.
    case bound(DeviceId)
    /// The store has no binding row.
    case unbound
}

/// The binding row's device.
private struct BoundDeviceRow: SQLRowDecodable, Sendable {
    /// The device.
    let device: DeviceId

    /// Decodes `device_id`; an invalid ID is `corruptRow`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        guard let device = try? DeviceId(try row.text(0)) else {
            throw row.failure(0, .outOfRange)
        }
        self.device = device
    }
}

/// Reads the binding row's device.
private enum BoundDeviceQuery: StoreQuery {
    /// The one row.
    case read

    /// No parameters.
    typealias Bindings = NoBindings
    /// The device.
    typealias Row = BoundDeviceRow

    /// The SQL.
    var sql: StaticString { "SELECT device_id FROM identity_binding WHERE id = 1" }

    /// `account`, the owner of `identity_binding`.
    var module: SchemaModuleID { IdentityBindingStore.accountModule }
}

/// Reads the binding row's user.
private enum BoundUserQuery: StoreQuery {
    /// The one row.
    case read

    /// No parameters.
    typealias Bindings = NoBindings
    /// The user and device.
    typealias Row = BoundUserRow

    /// The SQL; the left join keeps a dangling `user_nid` visible as a `NULL` user ID.
    var sql: StaticString {
        """
        SELECT u.user_id, b.device_id FROM identity_binding AS b
        LEFT JOIN user_ref AS u ON u.user_nid = b.user_nid
        WHERE b.id = 1
        """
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

/// Records `device_since` once.
private enum DeviceSinceStatement: StoreStatement {
    /// The instant in milliseconds, kept when one is recorded.
    case record

    /// The milliseconds.
    typealias Bindings = Int64

    /// The SQL.
    var sql: StaticString { "UPDATE identity_binding SET device_since = ? WHERE id = 1 AND device_since IS NULL" }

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

/// Sets the identity gate with its basis.
private enum GateWithBasisStatement: StoreStatement {
    /// The new gate and basis.
    case set

    /// The gate and basis codes.
    typealias Bindings = Parameters<IdentityGateState, IdentityGateBasis>

    /// The SQL.
    var sql: StaticString { "UPDATE identity_binding SET gate = ?, gate_basis = ? WHERE id = 1" }

    /// `account`, the owner of `identity_binding`.
    var module: SchemaModuleID { IdentityBindingStore.accountModule }
}

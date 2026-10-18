package import FabricCore
package import FabricStore

/// The guest upgrade journal (`guest_upgrade`, one row in the account store, EI 1.36): how far an attempt got.
///
/// The row is written before the attempt's first `/register` request (commit before act, backbone B3), rewritten as the
/// attempt moves on, and deleted when the attempt ends. While it exists, a definitive token rejection in either role is
/// `softLoggedOut(.upgradeInterrupted)`, never `retired` (EI 1.10 step 5), and the guest's upgrade is unresolved unless an
/// `active` registry row replaces it.
///
/// ```swift
/// try GuestUpgradeRecord.write(.requested, in: &txn)
/// if case .found(let step) = try GuestUpgradeRecord.read(in: snapshot) { resume(step) }
/// ```
package enum GuestUpgradeRecord {
    /// The journal's step as `source` shows it.
    package static func read<Source: GuestUpgradeSource & ~Copyable>(in source: borrowing Source) throws(StoreFailure) -> GuestUpgradeLookup {
        guard let row = try source.queryUpgrade() else {
            return .none
        }
        switch (row.step, row.device) {
        case (.requested, .none): return .found(.requested)
        case (.credentialsCommitted, .none): return .found(.credentialsCommitted)
        case (.answeredOnAnotherDevice, .some(let device)): return .found(.answeredOnAnotherDevice(device))
        case (.requested, .some), (.credentialsCommitted, .some), (.answeredOnAnotherDevice, .none):
            throw .corruptRow(RowLocation(module: .account, column: "guest_upgrade.device_id", defect: .outOfRange))
        }
    }

    /// Writes `step` as the journal's row, replacing any earlier step.
    package static func write(_ step: GuestUpgradeStep, in txn: inout WriteTransaction) throws(StoreFailure) {
        let device: String? =
            switch step {
            case .requested, .credentialsCommitted: nil
            case .answeredOnAnotherDevice(let device): device.rawValue
            }
        try txn.execute(GuestUpgradeWrite.upsert, Parameters(step.code, device), effect: .bookkeeping)
    }

    /// Deletes the row: the attempt ended.
    package static func delete(in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(GuestUpgradeDelete.row, NoBindings(), effect: .bookkeeping)
    }
}

/// The upgrade journal's steps (EI 1.36).
package enum GuestUpgradeStep: Sendable, Equatable {
    /// Committed before the attempt's first `/register` request.
    case requested
    /// The upgraded token is committed with access `member`.
    case credentialsCommitted
    /// The server answered for the same user on another device: committed before that device's account is created, so
    /// recovery can finish the creation and the guest's retirement (step 3).
    case answeredOnAnotherDevice(DeviceId)

    /// The stored code.
    var code: GuestUpgradeStepCode {
        switch self {
        case .requested: .requested
        case .credentialsCommitted: .credentialsCommitted
        case .answeredOnAnotherDevice: .answeredOnAnotherDevice
        }
    }
}

/// What the journal holds.
package enum GuestUpgradeLookup: Sendable, Equatable {
    /// No attempt is in flight.
    case none
    /// An attempt got this far.
    case found(GuestUpgradeStep)
}

/// A transaction or snapshot that can read the journal: the owner's write transaction and a reader's snapshot.
package protocol GuestUpgradeSource: ~Copyable {
    /// The journal's row, if any.
    func queryUpgrade() throws(StoreFailure) -> GuestUpgradeRow?
}

/// The owner's transaction reads the journal.
extension WriteTransaction: GuestUpgradeSource {
    /// The row through this transaction.
    package func queryUpgrade() throws(StoreFailure) -> GuestUpgradeRow? {
        try query(GuestUpgradeQuery.row, NoBindings()).first
    }
}

/// A reader's snapshot reads the journal.
extension ReadTransaction: GuestUpgradeSource {
    /// The row through this snapshot.
    package func queryUpgrade() throws(StoreFailure) -> GuestUpgradeRow? {
        try query(GuestUpgradeQuery.row, NoBindings()).first
    }
}

/// One `guest_upgrade` row as stored.
package struct GuestUpgradeRow: Sendable, Equatable, SQLRowDecodable {
    /// The step code.
    let step: GuestUpgradeStepCode
    /// The other device of `answeredOnAnotherDevice`.
    let device: DeviceId?

    /// Decodes `step, device_id`; an unknown code or a malformed device ID is `corruptRow`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        step = try row.code(GuestUpgradeStepCode.self, 0)
        let raw = try row.optionalText(1)
        switch raw {
        case .none:
            device = nil
        case .some(let text):
            guard let parsed = try? DeviceId(text) else {
                throw row.failure(1, .outOfRange)
            }
            device = parsed
        }
    }
}

/// Reads the journal's row.
private enum GuestUpgradeQuery: StoreQuery {
    /// The one row.
    case row

    /// No parameters.
    typealias Bindings = NoBindings
    /// The row.
    typealias Row = GuestUpgradeRow

    /// The SQL.
    var sql: StaticString { "SELECT step, device_id FROM guest_upgrade WHERE id = 1" }

    /// `account`.
    var module: SchemaModuleID { .account }
}

/// Writes the journal's row.
private enum GuestUpgradeWrite: StoreStatement {
    /// Insert or replace the one row.
    case upsert

    /// Step code, device ID.
    typealias Bindings = Parameters<GuestUpgradeStepCode, String?>

    /// The SQL.
    var sql: StaticString { "INSERT OR REPLACE INTO guest_upgrade (id, step, device_id) VALUES (1, ?, ?)" }

    /// `account`.
    var module: SchemaModuleID { .account }
}

/// Deletes the journal's row.
private enum GuestUpgradeDelete: StoreStatement {
    /// The one row.
    case row

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString { "DELETE FROM guest_upgrade WHERE id = 1" }

    /// `account`.
    var module: SchemaModuleID { .account }
}

/// What a credentials commit of an upgrade does to the journal.
package enum GuestUpgradeJournalChange: Sendable, Equatable {
    /// The journal moves to this step (`credentialsCommitted` with a member's token).
    case write(GuestUpgradeStep)
    /// The attempt ended (`notUpgraded`: the token is committed as a guest's again).
    case delete
}

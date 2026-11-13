import FabricCore
import FabricStore

/// FabricAccount's `identity_binding` row as far as FabricSync's and EI's reads of the account's own user and device
/// use it (`IdentityBindingStore.identity(in:)`): its `id`, `user_nid` and `device_id` columns, under the `account` module that owns the table,
/// and `device_since`, which EI records on a first sync batch that carries the server's time.
/// FabricSyncTests cannot import FabricAccount, whose module creates the whole row at login; a test store that reads
/// the own user adds this module instead (`SendHarness.make(binding: .bound)`), and one that reads none adds it without
/// its row (`.unbound`), since EI's module requires the table's module.
enum BindingFixtureModule: SchemaModule {
    /// `account`, the owner of `identity_binding`.
    static let id = SchemaModuleID("account")
    /// Version 1.
    static let currentVersion = SchemaVersion.first
    /// Every build reads it.
    static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes it.
    static let minWriterBuild = BuildFloor.anyBuild
    /// The binding row's identity columns.
    static let creation: [StaticString] = [
        "CREATE TABLE identity_binding (id INTEGER PRIMARY KEY CHECK (id = 1), user_nid INTEGER NOT NULL, device_id TEXT NOT NULL, device_since INTEGER) STRICT"
    ]
    /// No steps.
    static let steps: [MigrationStep] = []
}

/// Writes the binding row of the fixture module.
enum BindingFixtureStatement: StoreStatement {
    /// The one row, naming the interned user and the harness's device.
    case insert

    /// The user's integer.
    typealias Bindings = UserNid

    /// The SQL.
    var sql: StaticString { "INSERT INTO identity_binding (id, user_nid, device_id) VALUES (1, ?, 'SENDDEVICE')" }

    /// `account`.
    var module: SchemaModuleID { BindingFixtureModule.id }
}

/// Whether a harness store is bound to its user, as a store login created is.
enum HarnessBinding: Sendable {
    /// The binding table without its row: the store reads no own user (the send tests that never need one). The table is
    /// there because EI's module requires the module that owns it (`E2EEModule.requires`).
    case unbound
    /// The binding row names the harness's user.
    case bound
    /// The binding row names the harness's user and holds EI's crypto columns with the identity gate pending
    /// (`GatedBindingFixtureModule`), so EI's `prepareShares` reads the row and waits for the gate.
    case gatePending
}

/// FabricAccount's `identity_binding` row with the columns EI's `IdentityBindingStore` reads and writes besides the
/// identity (`watermark`, `watermark_commit`, `boot_session`, `gate`, `gate_basis`, `device_since`), for a harness whose sends reach
/// EI's share preparation (`SendHarness.make(binding: .gatePending)`). The row starts with the gate pending, as after
/// a boot-session change, so `prepareShares` answers `waiting(.gateUnconfirmed)` until a test confirms it.
enum GatedBindingFixtureModule: SchemaModule {
    /// `account`, the owner of `identity_binding`.
    static let id = SchemaModuleID("account")
    /// Version 1.
    static let currentVersion = SchemaVersion.first
    /// Every build reads it.
    static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes it.
    static let minWriterBuild = BuildFloor.anyBuild
    /// The binding row's identity and crypto columns.
    static let creation: [StaticString] = [
        """
        CREATE TABLE identity_binding (
          id INTEGER PRIMARY KEY CHECK (id = 1), user_nid INTEGER NOT NULL, device_id TEXT NOT NULL,
          watermark INTEGER NOT NULL, watermark_commit INTEGER, boot_session BLOB NOT NULL, gate INTEGER NOT NULL,
          gate_basis INTEGER NOT NULL, device_since INTEGER,
          CHECK ((watermark = 0) = (watermark_commit IS NULL))
        ) STRICT
        """
    ]
    /// No steps.
    static let steps: [MigrationStep] = []
}

/// Writes the gated fixture's binding row: the user, the harness's device, no watermark, a zero boot session, the gate
/// pending (1) on the server-marker basis (1).
enum GatedBindingFixtureStatement: StoreStatement {
    /// The one row.
    case insert

    /// The user's integer.
    typealias Bindings = UserNid

    /// The SQL.
    var sql: StaticString {
        "INSERT INTO identity_binding (id, user_nid, device_id, watermark, watermark_commit, boot_session, gate, gate_basis) VALUES (1, ?, 'SENDDEVICE', 0, NULL, zeroblob(16), 1, 1)"
    }

    /// `account`.
    var module: SchemaModuleID { GatedBindingFixtureModule.id }
}

/// Breaks the fixture's binding row as a damaged store would, for the reads that must call it corrupt.
enum BindingFixtureEdit: StoreStatement {
    /// The row's `user_nid` names no `user_ref` row.
    case danglingUser
    /// The row's device ID is empty, which no device ID is.
    case emptyDevice

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .danglingUser: "UPDATE identity_binding SET user_nid = (SELECT COALESCE(MAX(user_nid), 0) + 1000 FROM user_ref) WHERE id = 1"
        case .emptyDevice: "UPDATE identity_binding SET device_id = '' WHERE id = 1"
        }
    }

    /// `account`.
    var module: SchemaModuleID { BindingFixtureModule.id }
}

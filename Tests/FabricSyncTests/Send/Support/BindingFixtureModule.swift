import FabricCore
import FabricStore

/// FabricAccount's `identity_binding` row as far as FabricSync's and EI's reads of the account's own user and device
/// use it (`IdentityBindingStore.identity(in:)`): its `id`, `user_nid` and `device_id` columns, under the `account` module that owns the table.
/// FabricSyncTests cannot import FabricAccount, whose module creates the whole row at login; a test store that reads
/// the own user adds this module instead (`SendHarness.make(binding: .bound)`).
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
        "CREATE TABLE identity_binding (id INTEGER PRIMARY KEY CHECK (id = 1), user_nid INTEGER NOT NULL, device_id TEXT NOT NULL) STRICT"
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
    /// No binding row: the store reads no own user (the send tests that never need one).
    case unbound
    /// The binding row names the harness's user.
    case bound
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

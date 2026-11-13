import FabricStore

/// FabricAccount's `identity_binding` table as far as EI uses it on a store's syncs, for a test store with EI's module
/// in a target that cannot link FabricAccount (whose module creates the whole table). It holds the row key and
/// `device_since`, when this device started receiving (EI 1.20). The store's first sync batch that carries the server's
/// time records `device_since` (`IdentityBindingStore.recordDeviceSince`), and the classification of a message that
/// cannot be decrypted reads it.
///
/// Every store login made has the table and its one row. Without the table, such a batch fails with `no such table`,
/// which the engine takes for a storage fault and backs off from. Without the row, the batch's write would change
/// nothing, and a test that counts the store's writes would never see it. So the creation also writes the row, as login
/// does before a store first syncs; the store then starts with the row and no commit of its own. A schema module's
/// creation is otherwise DDL only, and this one is a test stand-in, outside `Sources/`, whose DDL the statement-plan
/// check (L11) reads as the schema.
///
/// ```swift
/// let modules = try SchemaModuleSet.accountStore(AccountSchema.dataCoreModules + [BindingStandInModule.self, E2EEModule.self])
/// ```
enum BindingStandInModule: SchemaModule {
    /// `account`, the owner of `identity_binding`.
    static let id = SchemaModuleID("account")
    /// Version 1.
    static let currentVersion = SchemaVersion.first
    /// Every build reads it.
    static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes it.
    static let minWriterBuild = BuildFloor.anyBuild
    /// The binding table's row key and `device_since`, and the row login writes, with nothing recorded yet.
    static let creation: [StaticString] = [
        "CREATE TABLE identity_binding (id INTEGER PRIMARY KEY CHECK (id = 1), device_since INTEGER) STRICT",
        "INSERT INTO identity_binding (id) VALUES (1)",
    ]
    /// No steps.
    static let steps: [MigrationStep] = []
}

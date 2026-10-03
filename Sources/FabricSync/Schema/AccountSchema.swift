package import FabricStore
internal import FabricWork

/// DC's account-store schema modules in creation order (backbone 10.3, DC 3, 5.1).
///
/// `AccountRuntime` (PN) adds EI's and PN's modules and hands the list to `SchemaModuleSet.accountStore`,
/// which puts FabricStore's `core` first. FabricSync is the lowest DC target that sees FabricWork's `work`
/// module beside the FabricStore-declared `datacore`, `sync` and `search`, so the list lives here.
///
/// ```swift
/// let modules = try SchemaModuleSet.accountStore(AccountSchema.dataCoreModules + e2eeModules + notifyModules)
/// ```
package enum AccountSchema {
    /// `datacore`, `work`, `sync` and `search`, in that order.
    package static let dataCoreModules: [any SchemaModule.Type] = [
        DataCoreModule.self, WorkModule.self, SyncModule.self, SearchModule.self,
    ]

    /// The account-store module set of DC alone (`core` first), for stores without EI's and PN's modules:
    /// tests, benchmarks and the fixtures of `Tests/FabricStoreTests/Fixtures/`.
    package static func dataCoreModuleSet() throws(SchemaModuleSetError) -> SchemaModuleSet {
        try SchemaModuleSet.accountStore(dataCoreModules)
    }
}

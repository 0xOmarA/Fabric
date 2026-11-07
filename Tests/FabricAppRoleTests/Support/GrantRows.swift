import FabricCore
import FabricRuntime
import FabricStore

/// Grant rows written straight into the registry's `agent_access` module (agent access 4.3, 8.2): the arrival journal's
/// switch counts a row's presence, never its verification, so a role's composition is checked against a row with an
/// opaque body in place of one the app's writer seals.
enum GrantRows {
    /// Writes one grant row naming `account` into the registry under `paths`.
    static func write(naming account: AccountKey, under paths: FabricPaths) async throws {
        let database = try await SharedDatabase.open(paths.registry, kind: .registry, modules: try SchemaModuleSet.registryWithAgentAccess, profile: .host).database
        try await database.write { txn throws(StoreFailure) in
            try txn.execute(
                GrantRowInsert.row, Parameters(Array(repeating: UInt8(0xB7), count: 16), Array(account.rawValue.utf8), Int64(1), Array(repeating: UInt8(0), count: 32)))
        }
    }
}

/// The insert of one grant row.
private enum GrantRowInsert: StoreStatement {
    /// One row: client key, account key, generation, body.
    case row

    /// The row's columns in order.
    typealias Bindings = Parameters<[UInt8], [UInt8], Int64, [UInt8]>

    /// The SQL.
    var sql: StaticString { "INSERT INTO access_grant (client_key, account_key, generation, body) VALUES (?, ?, ?, ?)" }
    /// `agent_access`.
    var module: SchemaModuleID { .agentAccess }
}

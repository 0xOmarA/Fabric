import FabricCore
import FabricSQLite
import Foundation

/// A registry whose account list cannot be read, as a damaged file leaves it: its `account` table moved aside under
/// another name, straight in `registry.sqlite`, so every read of the list fails (`RegistryFailure.store`) until the
/// table is put back, and then the list reads again. The registry the app holds open sees both changes at its next
/// read, as it sees another process's writes; no `accountsChanged` is posted.
enum UnreadableRegistry {
    /// Moves the `account` table of the registry under `paths` aside.
    static func make(under paths: FabricPaths) throws {
        try execute("ALTER TABLE account RENAME TO account_aside", under: paths)
    }

    /// Puts the table back.
    static func restore(under paths: FabricPaths) throws {
        try execute("ALTER TABLE account_aside RENAME TO account", under: paths)
    }

    /// Runs `sql` on a connection of its own to the registry under `paths`, as another process's writer does: it waits
    /// for a lock the app holds that instant, with the app writer's own `busy_timeout` (DC 2.1), instead of failing
    /// with `SQLITE_BUSY`.
    private static func execute(_ sql: String, under paths: FabricPaths) throws {
        let connection = try SQLiteConnection(path: paths.registry.path(percentEncoded: false), mode: .existingOnly)
        defer { connection.close() }
        try connection.setBusyTimeout(milliseconds: writerBusyTimeout)
        try connection.execute(sql)
    }

    /// The registry writer's `busy_timeout` in milliseconds (DC 2.1).
    private static let writerBusyTimeout: Int32 = 5000
}

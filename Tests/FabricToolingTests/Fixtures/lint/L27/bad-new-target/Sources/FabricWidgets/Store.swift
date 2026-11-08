import FabricSQLite

/// A new target is production until the rule names it.
enum Store {
    /// Installs the test VFS.
    static func install() throws {
        _ = try SQLiteTestVFS.installAsDefault()
    }
}

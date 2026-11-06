import FabricSQLite

/// Tests name the test VFS.
enum VFSTests {
    /// The VFS.
    static let vfs = try? SQLiteTestVFS.installAsDefault()
}

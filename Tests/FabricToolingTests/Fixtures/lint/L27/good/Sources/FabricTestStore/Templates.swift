import FabricSQLite

/// Test support names the test-only machinery freely.
enum Templates {
    /// A clone.
    static func clone(_ vfs: SQLiteTestVFS, _ world: SQLiteTestWorld) throws -> URL { try StoreTemplates.clone() }
    /// A rule.
    static let rule = CrashScopeRule(name: "x", match: .every, action: .halt)
}

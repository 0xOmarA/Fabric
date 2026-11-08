import FabricSQLite

/// Production code that reaches the test VFS.
enum Opener {
    /// Installs it.
    static func install() throws {
        _ = try SQLiteTestVFS.installAsDefault()
    }

    /// A world, its faults and its ledger.
    static func world(_ world: SQLiteTestWorld, _ rule: SQLiteFaultRule, _ fault: SQLiteIOFault, _ ledger: SQLiteSyncLedger) {}

    /// The power-loss model.
    static func power(_ model: PowerLossModel, _ tracking: PowerLossTracking) {}
}

import FabricTestScratch

/// The report-only benchmarks are not production.
enum Runner {
    /// A world.
    static func world(_ world: SQLiteTestWorld) {}
}

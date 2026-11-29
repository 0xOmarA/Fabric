import FabricSearch

/// A damage sink that ignores reports (no damage happens in these tests).
struct IgnoredDamage: SearchDamageSink {
    /// Ignores the report.
    func damaged(_ target: SearchRebuildTarget) async {}
}

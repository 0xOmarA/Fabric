package import FabricSQLite
package import Foundation

/// The test VFS as tests reach it (docs/TESTING.md "Stores"): installed as the process's default SQLite VFS once,
/// on first use, and the worlds that give a test its own sync ledger, I/O ordinals, faults and power cuts.
///
/// Debug builds of a test process install the VFS before their first connection anyway (`SQLiteConnection`), so
/// a test calls this only to get a world: register the world before the store under its root is opened, because
/// only files opened afterwards join it.
///
/// ```swift
/// let world = try TestStorage.world(at: fixtureRoot)
/// let writer = try await fixture.writer()
/// let before = world.ledger
/// try await writer.insertProbe(label: "one")
/// #expect(world.ledger.since(before).syncs(of: .wal, strength: .full) == 1)
/// ```
package enum TestStorage {
    /// The test VFS, installed as the default VFS of the process (once).
    package static func fileSystem() throws(SQLiteFailure) -> SQLiteTestVFS {
        try SQLiteTestVFS.installAsDefault()
    }

    /// A world over the SQLite files opened under `root` from now on; `tracking` keeps the pre-images a power cut
    /// needs (off unless the test cuts power, because it costs a read per write).
    package static func world(at root: URL, tracking: PowerLossTracking = .off) throws(SQLiteFailure)
        -> SQLiteTestWorld
    {
        try fileSystem().world(at: root, tracking: tracking)
    }
}

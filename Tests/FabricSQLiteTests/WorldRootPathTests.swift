import Foundation
import Testing

@testable import FabricSQLite

/// A test's file world claims the files SQLite opens under its root, whatever folder the runner chose (N28F-10): SQLite
/// names a file by its real path, `/private/…` for one under a folder macOS keeps in `/private` (the runner's temporary
/// folder among them), so a root spelled either way must claim it. Foundation's symlink resolution strips a leading
/// `/private`, which left every world under such a folder claiming nothing: its faults never fired and a test that armed
/// one saw the app succeed. `/etc` is such a folder that no test writes to, so it stands for them here.
struct WorldRootPathTests {
    /// Mistake: the world's root resolved by `resolvingSymlinksInPath`, `/private/etc` read back as `/etc`.
    @Test(arguments: ["/etc", "/private/etc"])
    func aWorldUnderAPrivateFolderClaimsTheFilesSQLiteNames(spelling: String) {
        // Arrange
        let root = URL(filePath: spelling, directoryHint: .isDirectory)

        // Act
        let world = SQLiteTestWorld(root: root, tracking: .off)

        // Assert
        #expect(world.relativePath(of: "/private/etc/app-root/ui.sqlite-wal") == "app-root/ui.sqlite-wal", "\(world.rootPrefix)")
    }
}

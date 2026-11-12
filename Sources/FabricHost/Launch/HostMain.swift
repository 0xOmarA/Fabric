internal import FabricHostKit
internal import FabricSQLite
internal import Foundation

/// The entry point of `FabricHost`, the test-only headless runtime of the system suites (backbone 1.5; PN 4.4). Every
/// part of the host lives in the library FabricHostKit, so an in-process rig composes the same host without a process;
/// this executable hands its command line to `HostEntry` and exits with the status it answers.
///
/// Before anything opens a store it installs the test processes' SQLite VFS (`SQLiteTestVFS`), as a test bundle's
/// process does: every connection keeps the pragmas production sets, and no sync flushes the disk. A real
/// `F_FULLFSYNC` per commit in each of the system suite's hosts queued behind every other process's flushes on the
/// shared Mac (the suite ran in 173 s instead of 368 s without them), while no host test is about power loss: a
/// killed host loses nothing the kernel holds, and power-loss durability is proven in process through the VFS's sync
/// ledger.
@main
enum HostMain {
    /// Runs the host of the command line and exits with its status.
    static func main() async {
        _ = try? SQLiteTestVFS.installAsDefault()
        exit(await HostEntry.run(Array(CommandLine.arguments.dropFirst())))
    }
}

import Foundation

/// The platform suite's state that belongs to the Mac rather than to a checkout, in
/// `~/Library/Application Support/Fabric Test Driver/`.
///
/// The settings `FabricTestDriver` changes (Focus, Login Items, notification settings) and the notification permission
/// PN-M8 decides are machine-wide, so their records cannot live in a checkout's `build/` folder: every worktree and
/// clone has its own, and `rm -rf build` or `git clean -xdf` deletes it. The driver keeps its settings journal here
/// (`SettingsJournal.machineWide` in `Sources/FabricTestDriver`), `scripts/test.sh platform` takes the run lock here
/// before it assembles the driver and holds it until the driver has quit, and PN-M8 writes its once-per-machine record
/// here. `TestDriverChecks` asserts that the driver reports this journal, and `scripts/test.sh` refuses a driver that
/// reports another one.
enum PlatformState {
    /// The folder.
    static let folder = URL.applicationSupportDirectory.appending(path: "Fabric Test Driver", directoryHint: .isDirectory)

    /// The driver's settings journal.
    static let journal = folder.appending(path: "settings-journal.jsonl")

    /// The run lock `scripts/test.sh` takes: a symbolic link, created atomically, whose target is the pid of the runner
    /// that owns the platform run.
    static let runLock = folder.appending(path: "platform-run.lock")

    /// PN-M8's record, kept for as long as `ScratchIdentity.permission`'s decision is (for good).
    static let permissionRecord = folder.appending(path: "platform-facts-PN-M8.json")

    /// The environment value through which `scripts/test.sh` passes the pid it made `runLock` point to.
    static let lockHolderVariable = "FABRIC_PLATFORM_LOCK_HOLDER"

    /// Throws unless this process runs under the platform run that holds the machine-wide lock: `scripts/test.sh`
    /// exported its own pid and the lock file still names it. A platform check started any other way (a second run, a
    /// hand-made `FABRIC_OPT_IN_SUITE=platform`) could change settings under another run's journal, so it does not
    /// start.
    static func requireRunLock() throws(PlatformCheckError) {
        guard let holder = ProcessInfo.processInfo.environment[lockHolderVariable] else {
            throw .runNotLocked(
                "no platform run lock: start the platform checks with scripts/test.sh platform --opt-in, which holds "
                    + runLock.path(percentEncoded: false))
        }
        let locked: String
        do {
            locked = try FileManager.default.destinationOfSymbolicLink(atPath: runLock.path(percentEncoded: false))
        } catch {
            throw .runNotLocked("cannot read the platform run lock \(runLock.path(percentEncoded: false)): \(error)")
        }
        guard locked == holder else {
            throw .runNotLocked(
                "the platform run lock \(runLock.path(percentEncoded: false)) names pid \(locked), not this run's \(holder)")
        }
    }
}

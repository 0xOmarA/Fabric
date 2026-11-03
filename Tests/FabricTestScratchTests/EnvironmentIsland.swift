import Darwin
import FabricTestScratch

/// FabricTestScratchTests' unsafe island (BB 1.6): Darwin's `setenv` takes C strings, which strict memory safety
/// marks unsafe, and `ProcessInfo` has no setter. An exit-test child names a private scratch root with it before its
/// first use of the facility, so its real first use sweeps a root no other process uses.
enum EnvironmentIsland {
    /// Why the environment could not be changed.
    enum Failure: Error {
        /// `setenv` failed with this `errno`.
        case setenvFailed(Int32)
    }

    /// Sets `FABRIC_TEST_SCRATCH_ROOT` (`ScratchRoot.environmentVariable`) of this process to `path`, so the
    /// facility's first use in this process resolves its root there.
    static func nameScratchRoot(_ path: String) throws(Failure) {
        guard unsafe setenv(ScratchRoot.environmentVariable, path, 1) == 0 else {
            throw .setenvFailed(errno)
        }
    }
}

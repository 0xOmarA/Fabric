import Foundation

/// Makes the folder of a lock file through POSIX.
func prepareLock(_ folder: String) {
    _ = mkdir(folder, 0o700)
}

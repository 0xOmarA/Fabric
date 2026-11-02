import Foundation

/// Stages a file in an account's `staging/`, making the account directory again when the wipe retired it.
func stage(_ bytes: Data, in staging: URL) throws {
    try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
    try bytes.write(to: staging.appending(path: "file"))
}

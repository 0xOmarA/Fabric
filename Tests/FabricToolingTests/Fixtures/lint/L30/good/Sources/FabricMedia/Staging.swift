import Foundation

/// Stages through an account folder; a comment may name createDirectory(at:) and mkdir(path).
func stage(_ bytes: Data, in staging: AccountFolder) throws {
    let note = "createDirectory(at: staging, withIntermediateDirectories: true) mkdir(path, 0o700)"
    try staging.create(.standard)
    try bytes.write(to: staging.url.appending(path: "file"))
    _ = note
}

/// The failure of a folder creation, which names the operation it reports.
func failure(_ error: any Error) -> FileSystemFailure {
    FileSystemFailure(.createDirectory, error: error)
}

import Foundation

/// Opens an account's inbox, making the account directory itself again when the wipe retired it.
func prepareInbox(_ directory: URL) throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
}

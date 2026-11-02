import Foundation

/// Test code makes its scratch folders as it likes.
func scratch(_ folder: URL) throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
}

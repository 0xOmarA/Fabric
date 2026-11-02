import Foundation

/// The store's creation, which the fixture's allowlist lists.
func prepareDirectories(_ spill: URL) throws {
    try FileManager.default.createDirectory(at: spill, withIntermediateDirectories: true)
}

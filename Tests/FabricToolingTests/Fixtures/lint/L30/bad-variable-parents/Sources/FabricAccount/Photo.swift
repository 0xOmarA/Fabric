import Foundation

/// Makes a picture folder, with its parents when `parents` says so.
func makeFolder(_ folder: URL, parents: Bool) throws {
    try FileManager.default.createDirectory(
        at: folder,
        withIntermediateDirectories: parents)
}

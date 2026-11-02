import Foundation

/// Makes one level only: never its parents (a comment may name withIntermediateDirectories: true).
func stage(_ staging: URL) throws {
    let note = "withIntermediateDirectories: true"
    try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [:])
    try FileManager.default.createDirectory(at: staging, withIntermediateDirectories:false)
    _ = note
}

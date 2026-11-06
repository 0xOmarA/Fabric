import Foundation

/// A cache whose allowlisted function is followed by a stored property whose initialiser makes the account's staging
/// folder with its parents: the closure lies outside the allowlisted function's body, so the entry does not lift it.
struct Cache {
    /// The allowlisted folder creation.
    static func makeDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    /// A creation after the allowlisted function, in no function at all.
    static let staging: Void = {
        try? FileManager.default.createDirectory(at: URL(filePath: "/data/accounts/k/staging"), withIntermediateDirectories: true)
    }()
}

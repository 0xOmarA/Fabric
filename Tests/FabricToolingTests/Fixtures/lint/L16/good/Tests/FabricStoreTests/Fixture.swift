import Foundation

// Never FileManager.default.temporaryDirectory or "/tmp/x": the scratch facility provides folders.
enum Fixture {
    /// Mentions NSTemporaryDirectory only in a comment and "temporaryDirectory" only in a string.
    static let note = "temporaryDirectory is banned; /tmpfoo and tmp/ are just text"
    static let relative = "build/tmp/out"
    static let temporaryDirectoryCount = 0
}

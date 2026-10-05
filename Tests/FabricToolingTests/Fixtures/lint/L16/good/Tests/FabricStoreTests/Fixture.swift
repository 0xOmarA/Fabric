import Foundation

// Never FileManager.default.temporaryDirectory or "/tmp/x": the scratch facility provides folders.
enum Fixture {
    /// Mentions NSTemporaryDirectory only in a comment and "temporaryDirectory" only in a string.
    static let note = "temporaryDirectory is banned; /tmpfoo and tmp/ are just text"
    static let relative = "build/tmp/out"
    static let temporaryDirectoryCount = 0
    /* Block comments /* nest */ and mention mkdtemp and "/tmp/old". */
    static let script = """
        echo "mkdtemp and temporaryDirectory are text here"; cd build/tmp/out
        // not a comment, still text: run/tmp
        \(relative.replacingOccurrences(of: "a", with: "b"))/out
        """
    static let raw = #"a "quoted" build/tmp path \(not interpolated)"#
    static let interpolated = "\(relative)/out and \("nested")/tmpfiles"
    #if DEBUG
    static let debug = true
    #endif

    /// Pointing a child's TMPDIR into its own folder is how peers stay in their run folder.
    static func childEnvironment(folder: String) -> [String: String] {
        var environment = ["TMPDIR": folder]
        environment["TMPDIR"] = folder
        return environment
    }
}

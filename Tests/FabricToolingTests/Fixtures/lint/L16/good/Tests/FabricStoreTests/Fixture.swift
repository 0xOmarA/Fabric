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

/// Setting a child's TMPDIR to a scratch folder, in every spelling the tests use, and shell commands that keep
/// their files in a folder they name.
enum ChildTemporaryFolder {
    /// Dictionary literals, merging and updateValue set TMPDIR; none of them reads it.
    static func environment(scope: URL, inherited: [String: String]) -> [String: String] {
        var environment = inherited.merging(["TMPDIR": scope.path(percentEncoded: false)]) { _, new in new }
        environment.updateValue(folder(in: scope), forKey: "TMPDIR")
        let peer = [
            "PYTHONUNBUFFERED": "1",
            "TMPDIR": scope.path(percentEncoded: false),
        ]
        return environment.merging(peer) { _, new in new }
    }

    /// A tmp folder inside a scratch scope is no system path, although its last part is `/tmp`.
    static func folder(in scope: URL) -> String { "\(scope.path)/tmp" }

    /// Shell assignments of TMPDIR set it for the commands they start.
    static let assignment = ["-c", "TMPDIR=\"$WORK/tmp\" swift build && export TMPDIR=\"$WORK/tmp\""]

    /// mktemp with a template of its own, in a quoted interpolation, after its options or as separate arguments.
    static func templated(_ folder: URL) -> [String] { ["-c", "mktemp -d \"\(folder.path)/x.XXXXXX\""] }
    static func direct(_ folder: URL) -> [String] { ["/usr/bin/mktemp", "-d", "\(folder.path)/x.XXXXXX"] }
    static let bundleScript = """
        WORK="$(mktemp -d "$ROOT/.build/bundle-tmp/run-XXXXXXXX")"
        """

    /// The word mktemp in a sentence is no command.
    static let words = "mktemp failed for the template"
}

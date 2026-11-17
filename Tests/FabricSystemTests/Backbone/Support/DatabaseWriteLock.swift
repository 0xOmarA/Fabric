import FabricTestHarness
import Foundation

/// Reads of one SQLite database by the system's `sqlite3`, a counterpart that shares no code with Fabric: its rows, and
/// whether a host holds its write lock.
enum DatabaseWriteLock {
    /// Whether a second `sqlite3`, waiting for no lock, is refused a write transaction on `file` (`sqlite3`'s output to
    /// a pipe is buffered, so the holder's own answer is not a signal); also how `QuietStop` sees that a frozen host
    /// holds the file's write lock.
    static func writeIsRefused(_ file: URL) throws -> Bool {
        let probe = Process()
        probe.executableURL = URL(filePath: "/usr/bin/sqlite3")
        probe.arguments = [file.path(percentEncoded: false), "PRAGMA busy_timeout = 0; BEGIN IMMEDIATE; ROLLBACK;"]
        probe.standardOutput = FileHandle.nullDevice
        probe.standardError = FileHandle.nullDevice
        try probe.run()
        probe.waitUntilExit()
        return probe.terminationStatus != 0
    }

    /// The single-column rows `query` selects from the database at `file`, read by the system's `sqlite3` opened read-only
    /// (`StoreToolRead`), as text; a read the tool could not make throws rather than reading as no rows.
    static func values(of query: String, in file: URL) throws -> [String] {
        try StoreToolRead.values(of: query, in: file.path(percentEncoded: false))
    }
}
